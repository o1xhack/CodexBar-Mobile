import CloudKit
import Foundation

/// Read-only integration example. Copy into the receiving app; no CodexBar SDK dependency.
/// Call once per account-scoped sync run. The caller serializes runs and owns its local database.
@available(iOS 15.0, macOS 12.0, *)
enum ProductivityReader {
    static let containerID = "iCloud.com.o1xhack.productivity"
    static let zoneID = CKRecordZone.ID(zoneName: "ProductivityV1", ownerName: CKCurrentUserDefaultName)

    struct Page {
        let records: [CKRecord]
        let deletions: [CKRecord.ID]
        let cursor: Data
        let moreComing: Bool
    }

    enum ReadError: Error { case invalidCursor, accountChanged }

    /// Resolve this before picking a local store. Never reuse an account A cursor in account B.
    static func accountKey(in container: CKContainer) async throws -> String {
        try await container.userRecordID().recordName
    }

    /// `commit` must check that consent/account generation is still current *in* the same local
    /// transaction as its upserts, removals and cursor write. Throw to leave the old cursor intact.
    static func catchUp(
        in container: CKContainer,
        account: String,
        from savedCursor: Data?,
        commit: (Page) async throws -> Void) async throws
    {
        var cursor: CKServerChangeToken?
        if let savedCursor {
            guard let decoded = try NSKeyedUnarchiver.unarchivedObject(
                ofClass: CKServerChangeToken.self, from: savedCursor)
            else { throw ReadError.invalidCursor }
            cursor = decoded
        }

        repeat {
            try Task.checkCancellation()
            guard try await self.accountKey(in: container) == account else { throw ReadError.accountChanged }
            let page = try await container.privateCloudDatabase.recordZoneChanges(
                inZoneWith: self.zoneID, since: cursor, resultsLimit: 200)
            // A successful operation can contain a failed individual record. Do not skip it.
            let records = try page.modificationResultsByID.values.map { try $0.get().record }
            let encoded = try NSKeyedArchiver.archivedData(
                withRootObject: page.changeToken, requiringSecureCoding: true)
            try Task.checkCancellation()
            guard try await self.accountKey(in: container) == account else { throw ReadError.accountChanged }
            try await commit(Page(records: records, deletions: page.deletions.map(\.recordID),
                                  cursor: encoded, moreComing: page.moreComing))
            cursor = page.changeToken
            if !page.moreComing { return }
        } while true
    }
}
