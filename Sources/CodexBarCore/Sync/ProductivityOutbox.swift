#if os(macOS)
import Foundation
import SQLite3

enum ProductivityError: Error { case storage, backpressure, invalid, account, transport, unavailable }

/// Call from the publisher's serialized critical section only. No source cursor may advance past
/// an uncommitted submission; dirty rows survive process death, including death after a cloud save.
final class ProductivityOutbox {
    private let db: OpaquePointer
    private let capacity: Int
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(url: URL, capacity: Int = 50000) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let handle
        else {
            sqlite3_close(handle)
            throw ProductivityError.storage
        }
        self.db = handle
        self.capacity = capacity
        sqlite3_busy_timeout(handle, 2000)
        self.encoder.outputFormatting = .sortedKeys
        try self.exec("PRAGMA synchronous=FULL")
        try self.exec("PRAGMA secure_delete=ON")
        try self.exec("CREATE TABLE IF NOT EXISTS consent (slot INTEGER PRIMARY KEY CHECK(slot=1), pin TEXT NOT NULL)")
        try self
            .exec(
                "CREATE TABLE IF NOT EXISTS facts (id TEXT PRIMARY KEY, payload TEXT NOT NULL, dirty INTEGER NOT NULL)")
        try self.exec("CREATE INDEX IF NOT EXISTS pending ON facts(dirty)")
    }

    deinit { sqlite3_close(self.db) }

    var pin: String? {
        get throws { try self.query("SELECT pin FROM consent").first }
    }

    var pending: Int {
        get throws { try Int(self.query("SELECT count(*) FROM facts WHERE dirty=1").first ?? "") ?? 0 }
    }

    // dirty: 0 = acknowledged, 1 = pending, 2 = rejected by remote decoder, never acknowledged.
    var quarantined: Int {
        get throws { try Int(self.query("SELECT count(*) FROM facts WHERE dirty=2").first ?? "") ?? 0 }
    }

    func quarantine(_ names: Set<String>, pin: String) throws {
        try self.transaction {
            guard try self.pin == pin else { throw ProductivityError.account }
            for name in names {
                try self.exec("UPDATE facts SET dirty=2, payload='' WHERE id=?", [name])
            }
        }
    }

    func authorize(_ pin: String) throws {
        if let current = try self.pin {
            guard pin == current else { throw ProductivityError.account }
        } else {
            try self.exec("INSERT INTO consent VALUES(1,?)", [pin])
        }
    }

    func disable() throws {
        try self.transaction {
            try self.exec("DELETE FROM consent")
            try self.exec("DELETE FROM facts")
        }
    }

    func submit(_ facts: [ProductivityFact], pin: String) throws {
        try self.transaction {
            guard try self.pin == pin else { throw ProductivityError.account }
            var pending = try self.pending
            for fact in facts {
                guard fact.isValid else { throw ProductivityError.invalid }
                let state = try self.query("SELECT dirty FROM facts WHERE id=?", [fact.recordName]).first
                if state == "2" { continue }
                let old = try self.fact(fact.recordName)
                let joined = old?.joined(with: fact) ?? fact
                guard joined != old else { continue }
                if state != "1" {
                    guard pending < self.capacity else { throw ProductivityError.backpressure }
                    pending += 1
                }
                try self.store(joined, dirty: true)
            }
        }
    }

    func batch() throws -> [ProductivityFact] {
        try self.query("SELECT payload FROM facts WHERE dirty=1 ORDER BY rowid LIMIT 100").map(self.decode)
    }

    /// Merge against *current* pending state; a late acknowledgement cannot swallow an intervening revoke.
    func acknowledge(_ saved: [ProductivityFact], pin: String) throws {
        try self.transaction {
            guard try self.pin == pin else { throw ProductivityError.account }
            for remote in saved {
                guard let current = try self.fact(remote.recordName) else { continue }
                let merged = current.joined(with: remote)
                try self.store(merged, dirty: merged != remote)
            }
            // Bound clean replay checkpoints. Replayed evicted rows still meet the server-side tombstone.
            try self.exec("""
            DELETE FROM facts WHERE rowid IN (
                SELECT rowid FROM facts WHERE dirty=0 ORDER BY rowid DESC LIMIT -1 OFFSET \(self.capacity)
            )
            """)
        }
    }

    private func fact(_ name: String) throws -> ProductivityFact? {
        try self.query("SELECT payload FROM facts WHERE id=? AND dirty<>2", [name]).first.map(self.decode)
    }

    private func decode(_ payload: String) throws -> ProductivityFact {
        let fact = try self.decoder.decode(ProductivityFact.self, from: Data(payload.utf8))
        guard fact.isValid else { throw ProductivityError.invalid }
        return fact
    }

    private func store(_ fact: ProductivityFact, dirty: Bool) throws {
        guard let payload = try String(bytes: self.encoder.encode(fact), encoding: .utf8) else {
            throw ProductivityError.invalid
        }
        try self.exec("INSERT OR REPLACE INTO facts VALUES(?,?,?)", [fact.recordName, payload, dirty ? "1" : "0"])
    }

    private func transaction(_ work: () throws -> Void) throws {
        try self.exec("BEGIN IMMEDIATE")
        do {
            try work()
            try self.exec("COMMIT")
        } catch {
            try? self.exec("ROLLBACK")
            throw error
        }
    }

    private func exec(_ sql: String, _ args: [String] = []) throws { _ = try self.query(sql, args) }

    private func query(_ sql: String, _ args: [String] = []) throws -> [String] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(self.db, sql, -1, &stmt, nil) == SQLITE_OK else { throw ProductivityError.storage }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                == SQLITE_OK else { throw ProductivityError.storage }
        }
        var rows: [String] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                guard let bytes = sqlite3_column_text(stmt, 0) else { throw ProductivityError.storage }
                rows.append(String(cString: bytes))
            case SQLITE_DONE: return rows
            default: throw ProductivityError.storage
            }
        }
    }
}
#endif
