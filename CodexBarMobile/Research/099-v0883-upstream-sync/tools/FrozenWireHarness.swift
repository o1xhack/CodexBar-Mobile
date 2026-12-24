import Foundation

/// The published 3.8.0 models and the 3.9.0 models are compiled separately. Each reader process
/// decodes, round-trips and merges records from both writers, in both orders. This validates
/// serialization and merge logic, not live CloudKit, APNs or cache convergence.
@main
struct Harness {
    static let now = Date(timeIntervalSince1970: 1_798_000_000)
    static let ids = ["codex", "kiro", "qwencloud", "vercel", "lumo"]

    static func window(_ id: String, _ used: Double, balance: String? = nil) -> SyncRateWindow {
        SyncRateWindow(
            id: id, label: id, usedPercent: used, windowMinutes: 300,
            resetsAt: self.now.addingTimeInterval(3600), resetDescription: nil, balanceDescription: balance)
    }

    static func provider(_ id: String, new: Bool, device: String) -> ProviderUsageSnapshot? {
        // Lumo reports a balance without an account, so each Mac keeps its own record.
        let isLumo = id == "lumo"
        if isLumo, !new { return nil }
        var windows: [SyncRateWindow] = isLumo ? [] : [self.window("primary", 30)]
        var details: [SyncProviderDetailSection] = []
        switch id {
        case "qwencloud":
            windows.append(self.window("monthly", 25, balance: new ? "1,250 / 5,000 credits used" : nil))
        case "vercel" where new:
            windows.append(self.window("token-pass-monthly", 40))
        case "lumo":
            details = [.init(title: "Credits", rows: [.init(label: "Balance", value: "$12.50")])]
        default: break
        }
        let samples: [SyncUtilizationEntry] = (0..<30).map { day in
            let captured = self.now.addingTimeInterval(Double(day - 30) * 86400)
            return SyncUtilizationEntry(capturedAt: captured, usedPercent: Double(day % 7) * 10, resetsAt: nil)
        }
        let weekly = SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: samples)
        return ProviderUsageSnapshot(
            providerID: id, providerName: id, primary: windows.first, secondary: nil,
            accountEmail: nil, loginMethod: id == "kiro" ? (new ? "KIRO PRO" : "Google") : nil,
            statusMessage: nil, isError: false, lastUpdated: self.now,
            rateWindows: windows,
            utilizationHistory: id == "codex" ? [weekly] : nil,
            accountIdentities: isLumo ? nil : [id + ":email:fixture@example.test"],
            accountRecordKey: isLumo ? "device-" + device : nil,
            details: details)
    }

    static func envelopes(_ directory: String) throws -> [ProviderUsageEnvelope] {
        try self.ids.compactMap { id in
            let path = URL(fileURLWithPath: directory).appendingPathComponent(id + ".json")
            guard FileManager.default.fileExists(atPath: path.path) else { return nil }
            let value = try CloudSyncConstants.makeJSONDecoder().decode(
                ProviderUsageEnvelope.self, from: Data(contentsOf: path))
            let restored = try CloudSyncConstants.makeJSONDecoder().decode(
                ProviderUsageEnvelope.self, from: CloudSyncConstants.makeJSONEncoder().encode(value))
            precondition(restored == value)
            // The writer's version is in the directory name; either reader must see exactly what it wrote.
            let fromNewMac = URL(fileURLWithPath: directory).lastPathComponent.hasPrefix("new-")
            let expected = self.provider(id, new: fromNewMac, device: value.deviceID)
            precondition(value.provider == expected, "\(id) changed in transit")
            return value
        }
    }

    static func main() throws {
        let args = CommandLine.arguments
        #if NEW_WIRE
        let new = true
        #else
        let new = false
        #endif
        if args[1] == "write" {
            for id in self.ids {
                guard let provider = self.provider(id, new: new, device: args[3]) else { continue }
                let value = ProviderUsageEnvelope(
                    deviceID: args[3], deviceName: args[3], appVersion: "fixture",
                    mobileVersion: nil, syncTimestamp: self.now, notificationPushEnabled: false, provider: provider)
                try CloudSyncConstants.makeJSONEncoder().encode(value)
                    .write(to: URL(fileURLWithPath: args[2]).appendingPathComponent(id + ".json"))
            }
            return
        }
        let catalog = QuotaProviderList.providers.map(\.id)
        precondition(catalog.last == (new ? "vercel" : "googleaiultra"))
        precondition(!catalog.contains("lumo"))
        let a = try self.envelopes(args[2])
        if args[1] == "read" {
            precondition(a.count >= 4 && a.allSatisfy { $0.deviceID == args[3] })
            print("PASS independent reader: \(a.count) envelopes")
            return
        }
        let b = try self.envelopes(args[3])
        for id in self.ids {
            let sources = (a + b).filter { $0.provider.providerID == id }.map {
                SyncedUsageSnapshot(
                    providers: [$0.provider], syncTimestamp: $0.syncTimestamp,
                    deviceName: $0.deviceName, deviceID: $0.deviceID)
            }
            guard !sources.isEmpty else { continue }
            for ordering in [sources, Array(sources.reversed())] {
                guard let merged = ProviderSnapshotMerger.mergeSnapshots(ordering) else { fatalError("merge failed") }
                // Shared accounts become one card, also when two Macs label the Kiro account differently.
                let expected = id == "lumo" ? sources.count : 1
                precondition(merged.providers.count == expected, "\(id): \(merged.providers.count) != \(expected)")
                if id == "codex" {
                    precondition(merged.providers[0].utilizationHistory?.first?.entries.isEmpty == false)
                }
            }
        }
        print("PASS two-writer merge in both orders")
    }
}
