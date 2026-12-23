import Foundation

/// The published 3.7.1 models and the 3.8.0 models are compiled separately. Each reader process
/// decodes, round-trips and merges records from both writers, in both orders. This validates
/// serialization and merge logic, not live CloudKit, APNs or cache convergence.
@main
struct Harness {
    static let now = Date(timeIntervalSince1970: 1_798_000_000)
    static let newServices = ["meshy", "higgsfield", "googleaiultra"]
    static let ids = ["claude", "codex", "antigravity", "vercel"] + newServices

    static func provider(_ id: String, new: Bool, device: String) -> ProviderUsageSnapshot? {
        let isNewService = self.newServices.contains(id)
        if isNewService, !new { return nil }
        var window = SyncRateWindow(
            id: "primary", label: "Session", usedPercent: 30, windowMinutes: 300,
            resetsAt: self.now.addingTimeInterval(3600), resetDescription: nil)
        var details: [SyncProviderDetailSection] = []
        #if NEW_WIRE
        switch id {
        case "antigravity":
            window = SyncRateWindow(
                id: "primary", label: "Claude 5-hour", usedPercent: 30, usageKnown: false, windowMinutes: 300,
                resetsAt: self.now.addingTimeInterval(3600), resetDescription: nil, isBlockedByWeeklyLimit: true)
        case "claude":
            details = [.init(title: "Claude Duet credit", rows: [.init(
                id: "claude-duet-credit", label: "Remaining credit", value: "$60.00 of $80.00 remaining",
                secondaryValue: "Resets 2026-12-30T00:00:00Z", progress: .init(used: 20, total: 80))])]
        case "codex":
            details = [.init(title: "Credits", rows: [.init(
                label: "Monthly credits", value: "123.5 used · No cap", usageValue: 123.5)])]
        case "meshy", "higgsfield":
            details = [.init(title: "Credits", rows: [.init(label: "Balance", value: "1,240.5")])]
        default: break
        }
        #endif
        let hasQuota = id != "meshy" && id != "higgsfield"
        let samples: [SyncUtilizationEntry] = (0..<30).map { day in
            let captured = self.now.addingTimeInterval(Double(day - 30) * 86400)
            return SyncUtilizationEntry(capturedAt: captured, usedPercent: Double(day % 7) * 10, resetsAt: nil)
        }
        let weekly = SyncUtilizationSeries(name: "weekly", windowMinutes: 10080, entries: samples)
        return ProviderUsageSnapshot(
            providerID: id, providerName: id, primary: hasQuota ? window : nil, secondary: nil,
            accountEmail: nil, loginMethod: nil, statusMessage: nil, isError: false, lastUpdated: self.now,
            rateWindows: hasQuota ? [window] : [],
            utilizationHistory: id == "codex" ? [weekly] : nil,
            accountIdentities: isNewService ? nil : [id + ":email:fixture@example.test"],
            accountRecordKey: isNewService ? "device-" + device : nil,
            details: details)
    }

    static func envelopes(_ directory: String) throws -> [ProviderUsageEnvelope] {
        try self.ids.compactMap { id in
            let path = URL(fileURLWithPath: directory).appendingPathComponent(id + ".json")
            guard FileManager.default.fileExists(atPath: path.path) else { return nil }
            let data = try Data(contentsOf: path)
            let value = try CloudSyncConstants.makeJSONDecoder().decode(ProviderUsageEnvelope.self, from: data)
            let restored = try CloudSyncConstants.makeJSONDecoder().decode(
                ProviderUsageEnvelope.self, from: CloudSyncConstants.makeJSONEncoder().encode(value))
            precondition(restored == value)
            let raw = String(decoding: data, as: UTF8.self)
            if id == "antigravity" {
                let blocked = raw.contains("isBlockedByWeeklyLimit")
                // Either reader must show unknown usage, never an invented percentage.
                precondition(value.provider.rateWindows.first?.usageKnown == !blocked)
                #if NEW_WIRE
                precondition(value.provider.rateWindows.first?.isBlockedByWeeklyLimit == (blocked ? true : nil))
                #endif
            }
            if id == "claude", raw.contains("claude-duet-credit") {
                precondition(value.provider.details.first?.rows.first?.value == "$60.00 of $80.00 remaining")
            }
            if id == "codex" {
                precondition(value.provider.utilizationHistory?.first?.entries.count == 30)
                if raw.contains("No cap") {
                    precondition(value.provider.details.first?.rows.first?.usageValue == 123.5)
                }
            }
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
        precondition(catalog.last == (new ? "googleaiultra" : "morse"))
        precondition(!catalog.contains("meshy") && !catalog.contains("higgsfield"))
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
                // Shared accounts become one card; device-scoped balances stay separate.
                let expected = self.newServices.contains(id) ? sources.count : 1
                precondition(merged.providers.count == expected, "\(id): \(merged.providers.count) != \(expected)")
                if id == "codex" {
                    precondition(merged.providers[0].utilizationHistory?.first?.entries.isEmpty == false)
                }
            }
        }
        print("PASS two-writer merge in both orders")
    }
}
