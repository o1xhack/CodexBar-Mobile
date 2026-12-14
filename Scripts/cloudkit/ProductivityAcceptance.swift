import CloudKit
import CryptoKit
import Foundation

@main
enum ProductivityAcceptance {
    enum Failure: Error { case fixture, receipt, accountChanged }

    #if PRODUCTIVITY_TEST_PROBE
    static let bundleID = "com.o1xhack.codexbar.productivitytest"
    #else
    static let bundleID = "com.o1xhack.codexbar"
    #endif

    struct Receipt: Codable {
        let nonce: UUID
        let accountTag: String
        let bundleID: String? // Legacy receipts were produced only by the final-candidate identity.
    }

    static func digest(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func fixture(_ nonce: UUID) -> ProductivityFact {
        .event(source: "codex", id: digest("CodexBar/productivity-acceptance/v1/\(nonce.uuidString)"),
               at: Date(timeIntervalSince1970: 946684800), tokens: 7)
    }

    static func verify(_ record: CKRecord, fact: ProductivityFact) throws {
        guard Set(record.allKeys()) == ["source", "kind", "occurredAt", "tokens"],
              record.recordID.zoneID.zoneName == "ProductivityV1",
              try ProductivityCloudTransport.read(record, matching: fact) == fact,
              (record["tokens"] as? NSNumber)?.doubleValue == 7 else { throw Failure.fixture }
    }

    static func fetch(_ db: CKDatabase, id: CKRecord.ID) async throws -> CKRecord? {
        do { return try await db.record(for: id) } catch let error as CKError
            where error.code == .unknownItem || error.code == .zoneNotFound { return nil }
    }

    static func cleanup(_ db: CKDatabase, id: CKRecord.ID, fact: ProductivityFact, owner: String) async throws {
        let transport = ProductivityCloudTransport()
        guard try await transport.account() == owner else { throw Failure.accountChanged }
        if let record = try await fetch(db, id: id) {
            try verify(record, fact: fact) // Never delete a conflicting or unrecognized record.
            guard try await transport.account() == owner else { throw Failure.accountChanged }
            _ = try await db.deleteRecord(withID: id)
        }
        guard try await transport.account() == owner, try await fetch(db, id: id) == nil,
              try await transport.account() == owner else { throw Failure.receipt }
    }

    static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        guard Bundle.main.bundleIdentifier == bundleID else { throw Failure.receipt }
        if args == ["--dry-run"] {
            let fact = fixture(UUID())
            let zone = CKRecordZone.ID(zoneName: "ProductivityV1", ownerName: CKCurrentUserDefaultName)
            let record = CKRecord(recordType: ProductivityCloudTransport.recordType,
                                  recordID: CKRecord.ID(recordName: fact.recordName, zoneID: zone))
            guard fact.isValid else { throw Failure.fixture }
            ProductivityCloudTransport.write(fact, to: record)
            try verify(record, fact: fact)
            record["tokens"] = 8
            do { try verify(record, fact: fact) } catch Failure.fixture {
                print("PASS [\(bundleID)]: local writer/reader fixture and mismatch refusal; no CloudKit request.")
                return
            }
            throw Failure.fixture
        }
        guard args.count == 2, ["--run", "--cleanup"].contains(args[0]),
              ProductivityCloudTransport.hasEntitlements,
              ProductivityCloudTransport.containerID == "iCloud.com.o1xhack.productivity",
              ProductivityCloudTransport.recordType == "ProductivityUsageV1" else { throw Failure.receipt }
        let path = URL(fileURLWithPath: args[1])
        let transport = ProductivityCloudTransport()
        let owner = try await transport.account()
        let receipt: Receipt
        if args[0] == "--run" {
            let nonce = UUID()
            receipt = Receipt(nonce: nonce, accountTag: digest("\(nonce.uuidString):\(owner)"), bundleID: bundleID)
        } else {
            receipt = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: path))
            guard (receipt.bundleID ?? "com.o1xhack.codexbar") == bundleID,
                  receipt.accountTag == digest("\(receipt.nonce.uuidString):\(owner)") else { throw Failure.accountChanged }
        }
        let fact = fixture(receipt.nonce)
        let id = CKRecord.ID(recordName: fact.recordName, zoneID: .init(zoneName: "ProductivityV1", ownerName: owner))
        let db = CKContainer(identifier: ProductivityCloudTransport.containerID).privateCloudDatabase
        if args[0] == "--run" {
            guard try await fetch(db, id: id) == nil else { throw Failure.fixture }
            // Persist recovery identity after ruling out collisions and before any mutation.
            try JSONEncoder().encode(receipt).write(to: path, options: .withoutOverwriting)
            do {
                guard try await transport.publish([fact], owner: owner) == [fact],
                      let record = try await fetch(db, id: id) else { throw Failure.fixture }
                try verify(record, fact: fact)
            } catch {
                // Ambiguous server completion is possible. Attempt scoped cleanup and retain
                // the receipt on every failure so the operator can recheck after reconnection.
                try await cleanup(db, id: id, fact: fact, owner: owner)
                throw error
            }
        }
        try await cleanup(db, id: id, fact: fact, owner: owner)
        try FileManager.default.removeItem(at: path)
        print(args[0] == "--run" ? "PASS [\(bundleID)]: Production signed write, exact-ID readback, deletion and absence verified."
            : "PASS [\(bundleID)]: synthetic ID absent for the receipt account (cleanup only).")
    }

    static func main() async {
        do { try await run() } catch {
            // CK errors can include record IDs, account IDs and server payloads; never log descriptions.
            let code = (error as? CKError).map { " CKError=\($0.code.rawValue)" } ?? ""
            print("FAIL:\(code) No acceptance claim. If a receipt exists, retain it and rerun --cleanup on the original account.")
            exit(1)
        }
    }
}
