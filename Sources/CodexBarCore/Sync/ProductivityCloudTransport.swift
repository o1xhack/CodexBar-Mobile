#if os(macOS)
import CloudKit
import Foundation
import Security

protocol ProductivityTransport: Sendable {
    func account() async throws -> String
    func publish(_ facts: [ProductivityFact], owner: String) async throws -> [ProductivityFact]
}

/// Internal routing metadata only; expose a count, never the record names, in diagnostics.
struct MalformedProductivityRecords: Error { let names: Set<String> }

struct ProductivityCloudTransport: ProductivityTransport {
    static let containerID = "iCloud.com.o1xhack.productivity"
    static let recordType = "ProductivityUsageV1"

    static let hasEntitlements: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        func entitlement(_ key: String) -> Any? { SecTaskCopyValueForEntitlement(task, key as CFString, nil) }
        let services = entitlement("com.apple.developer.icloud-services") as? [String]
        let containers = entitlement("com.apple.developer.icloud-container-identifiers") as? [String]
        return services?.contains("CloudKit") == true && containers?.contains(Self.containerID) == true
            && entitlement("com.apple.developer.icloud-container-environment") as? String == "Production"
    }()

    func account() async throws -> String {
        // CKContainer(identifier:) may raise an Objective-C exception for an unentitled CLI/debug build.
        guard Self.hasEntitlements else { throw ProductivityError.unavailable }
        let container = CKContainer(identifier: Self.containerID)
        guard try await container.accountStatus() == .available else { throw ProductivityError.account }
        let name = try await container.userRecordID().recordName
        guard !name.isEmpty, name != CKCurrentUserDefaultName else { throw ProductivityError.account }
        return name
    }

    func publish(_ facts: [ProductivityFact], owner: String) async throws -> [ProductivityFact] {
        try Task.checkCancellation()
        guard try await self.account() == owner else { throw ProductivityError.account }
        let database = CKContainer(identifier: Self.containerID).privateCloudDatabase
        // Never construct a write destination with CKCurrentUserDefaultName: queued work belongs
        // to one concrete owner, including if the system changes accounts while an operation runs.
        let zone = CKRecordZone.ID(zoneName: "ProductivityV1", ownerName: owner)
        do { _ = try await database.recordZone(for: zone) } catch let error as CKError
            where error.code == .zoneNotFound
        {
            try Task.checkCancellation()
            _ = try await database.save(CKRecordZone(zoneID: zone))
        }
        let ids = facts.map { CKRecord.ID(recordName: $0.recordName, zoneID: zone) }
        let existing = try await database.records(for: ids)
        let (writes, joined) = try Self.prepare(facts, zone: zone, existing: existing)
        if !writes.isEmpty {
            guard try await self.account() == owner else { throw ProductivityError.account }
            try Task.checkCancellation()
            let change = try await database.modifyRecords(
                saving: writes,
                deleting: [],
                savePolicy: .ifServerRecordUnchanged,
                atomically: true)
            guard change.saveResults.count == writes.count else { throw ProductivityError.transport }
            for result in change.saveResults.values {
                _ = try result.get()
            }
        }
        return joined
    }

    static func prepare(
        _ facts: [ProductivityFact],
        zone: CKRecordZone.ID,
        existing: [CKRecord.ID: Result<CKRecord, Error>]) throws -> ([CKRecord], [ProductivityFact])
    {
        let canonical = CKRecordZone.ID(zoneName: zone.zoneName, ownerName: CKCurrentUserDefaultName)
        var writes: [CKRecord] = []
        var joined: [ProductivityFact] = []
        var malformed: Set<String> = []
        for fact in facts {
            let id = CKRecord.ID(recordName: fact.recordName, zoneID: zone)
            // Some CK APIs normalize the zone owner to the current-user alias. Accept only this
            // zone and a server-tagged existing row; every insertion has the explicit owner ID.
            let normalizedID = CKRecord.ID(recordName: id.recordName, zoneID: canonical)
            guard let result = existing[id] ?? existing[normalizedID] else { throw ProductivityError.transport }
            switch result {
            case let .success(record):
                guard record.recordID == id || record.recordID == normalizedID
                else { throw ProductivityError.transport }
                let remote: ProductivityFact
                do { remote = try Self.read(record, matching: fact) } catch ProductivityError.invalid {
                    malformed.insert(fact.recordName)
                    continue
                }
                guard record.recordChangeTag != nil else { throw ProductivityError.transport }
                let merged = remote.joined(with: fact)
                joined.append(merged)
                if merged != remote {
                    Self.write(merged, to: record)
                    writes.append(record)
                }
            case let .failure(error as CKError) where error.code == .unknownItem:
                let record = CKRecord(recordType: Self.recordType, recordID: id)
                Self.write(fact, to: record)
                writes.append(record)
                joined.append(fact)
            case let .failure(error): throw error
            }
        }
        // Nothing has been saved. Quarantine just these identities; the next batch immediately
        // refetches and compare-and-swaps the remaining records without the poison rows.
        guard malformed.isEmpty else { throw MalformedProductivityRecords(names: malformed) }
        return (writes, joined)
    }

    static func write(_ fact: ProductivityFact, to record: CKRecord) {
        record["source"] = fact.source
        record["kind"] = fact.kind.rawValue
        record["occurredAt"] = fact.at
        record["calendarDay"] = fact.calendarDay
        record["timeZone"] = fact.timeZone
        record["tokens"] = fact.tokens.map(NSNumber.init(value:))
    }

    static func read(_ record: CKRecord, matching fact: ProductivityFact) throws -> ProductivityFact {
        guard record.recordType == self.recordType, record.recordID.recordName == fact.recordName,
              record["source"] as? String == fact.source, let kind = record["kind"] as? String
        else { throw ProductivityError.invalid }
        let remote: ProductivityFact
        switch ProductivityFact.Kind(rawValue: kind) {
        case .revoked:
            guard ["tokens", "occurredAt", "timeZone", "calendarDay"].allSatisfy({ record[$0] == nil })
            else { throw ProductivityError.invalid }
            remote = .revoke(source: fact.source, id: fact.id)
        case .event:
            guard let at = record["occurredAt"] as? Date, record["calendarDay"] == nil, record["timeZone"] == nil
            else { throw ProductivityError.invalid }
            remote = try .event(source: fact.source, id: fact.id, at: at, tokens: self.count(record))
        case .day:
            guard let day = record["calendarDay"] as? String, let zone = record["timeZone"] as? String,
                  record["occurredAt"] == nil else { throw ProductivityError.invalid }
            remote = try .day(source: fact.source, id: fact.id, day: day, timeZone: zone, tokens: self.count(record))
        case nil: throw ProductivityError.invalid
        }
        guard remote.isValid else { throw ProductivityError.invalid }
        return remote
    }

    private static func count(_ record: CKRecord) throws -> Int {
        guard let number = record["tokens"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = Int(number.stringValue), count >= 0 else { throw ProductivityError.invalid }
        return count
    }
}
#endif
