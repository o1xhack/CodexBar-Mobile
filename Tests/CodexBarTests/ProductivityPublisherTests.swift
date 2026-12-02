#if os(macOS)
import CloudKit
import Foundation
import Testing
@testable import CodexBarCore

struct ProductivityPublisherTests {
    private let id = String(repeating: "a", count: 64)
    private let when = Date(timeIntervalSince1970: 1_735_689_600.123)
    private var event: ProductivityFact {
        .event(source: "codex", id: self.id, at: self.when, tokens: 71)
    }

    private var revoke: ProductivityFact {
        .revoke(source: "codex", id: self.id)
    }

    private func url() -> URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "store.sqlite")
    }

    @Test func `committed queue survives reopening and a late upload cannot resurrect a withdrawal`() throws {
        let url = self.url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        do {
            let first = try ProductivityOutbox(url: url)
            try first.authorize("account A")
            try first.submit([self.event, self.event], pin: "account A")
            #expect(try first.batch() == [self.event])
        }
        let second = try ProductivityOutbox(url: url)
        #expect(try second.batch() == [self.event])
        try second.submit([self.revoke], pin: "account A")
        try second.acknowledge([self.event], pin: "account A")
        #expect(try second.batch() == [self.revoke])
        try second.acknowledge([self.revoke], pin: "account A")
        try second.submit([self.event], pin: "account A")
        #expect(try second.pending == 0)
        #expect(throws: ProductivityError.account) { try second.submit([self.event], pin: "account B") }
    }

    @Test func `independent writers replaying conflicting events converge to one durable tombstone`() async throws {
        let url = self.url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let checkpoint = try ProductivityOutbox(url: url)
        try checkpoint.authorize("owner")
        let conflict = ProductivityFact.event(source: "codex", id: self.id, at: self.when, tokens: 72)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for fact in [self.event, conflict, conflict, self.event] {
                group.addTask {
                    let writer = try ProductivityOutbox(url: url)
                    try writer.submit([fact], pin: "owner")
                }
            }
            try await group.waitForAll()
        }
        #expect(try checkpoint.batch() == [self.revoke])
    }

    @Test func `capacity and invalid facts reject the whole transaction without advancing the checkpoint`() throws {
        let url = self.url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let box = try ProductivityOutbox(url: url, capacity: 1)
        try box.authorize("owner")
        let extra = ProductivityFact.event(source: "claude", id: self.id, at: self.when, tokens: 4)
        #expect(throws: ProductivityError.backpressure) { try box.submit([self.event, extra], pin: "owner") }
        #expect(try box.pending == 0)
        let raw = ProductivityFact.revoke(source: "cursor", id: "a raw provider ID must never reach disk")
        #expect(throws: ProductivityError.invalid) { try box.submit([self.event, raw], pin: "owner") }
        #expect(try box.pending == 0)
        try box.submit([self.event], pin: "owner")
        try box.submit([self.revoke], pin: "owner")
        #expect(try box.batch() == [self.revoke])
        try box.disable()
        #expect(try box.pin == nil)
        #expect(try box.pending == 0)
    }

    @Test func `day corrections withdraw in either order and CloudKit payloads clear obsolete fields`() throws {
        let large = ProductivityFact.day(
            source: "minimax",
            id: self.id,
            day: "2026-11-30",
            timeZone: "source-local",
            tokens: 11)
        let small = ProductivityFact.day(
            source: "minimax",
            id: self.id,
            day: "2026-11-30",
            timeZone: "source-local",
            tokens: 8)
        let revoked = ProductivityFact.revoke(source: "minimax", id: self.id)
        #expect(large.joined(with: small) == revoked)
        #expect(small.joined(with: large) == revoked)
        #expect(revoked.joined(with: large) == revoked)
        let record = CKRecord(
            recordType: ProductivityCloudTransport.recordType,
            recordID: .init(recordName: large.recordName))
        ProductivityCloudTransport.write(large, to: record)
        #expect(try ProductivityCloudTransport.read(record, matching: large) == large)
        #expect(Set(record.allKeys()) == ["source", "kind", "calendarDay", "timeZone", "tokens"])
        ProductivityCloudTransport.write(revoked, to: record)
        #expect(Set(record.allKeys()) == ["source", "kind"])
        #expect(try ProductivityCloudTransport.read(record, matching: small) == revoked)
    }

    @Test func `default off performs no I/O and an unavailable signed host never binds consent`() async throws {
        let url = self.url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let cloud = StubCloud()
        let publisher = ProductivityPublisher(url: url, transport: cloud)
        publisher.start()
        #expect(!publisher.submit([self.event]))
        #expect(await cloud.checks == 0)
        #expect(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        await cloud.setUnavailable()
        publisher.setConsent(true)
        try await self.wait { publisher.status.phase == .unavailable }
        #expect(!publisher.isCollecting)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func `source local days gain one known zone but conflicting zones or totals permanently withdraw`() {
        func day(_ zone: String, _ tokens: Int = 8) -> ProductivityFact {
            .day(source: "minimax", id: self.id, day: "2026-11-30", timeZone: zone, tokens: tokens)
        }
        let unknown = day("source-local")
        let utc = day("UTC")
        let other = day("Asia/Shanghai")
        let revoked = ProductivityFact.revoke(source: "minimax", id: self.id)
        #expect(unknown.joined(with: utc) == utc)
        #expect(utc.joined(with: unknown) == utc)
        for sequence in [
            [unknown, utc, other],
            [utc, other, unknown],
            [other, unknown, utc],
            [day("source-local", 7), utc, unknown],
            [unknown, day("UTC", 9), utc],
        ] {
            let result = sequence.dropFirst().reduce(sequence[0]) { $0.joined(with: $1) }
            #expect(result == revoked)
            #expect(result.joined(with: utc) == revoked)
        }
    }

    @Test func `malformed cloud record is durably rejected without acknowledging it or starving peers`() async throws {
        let url = self.url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let cloud = StubCloud()
        let good = ProductivityFact.event(source: "pi", id: self.id, at: self.when, tokens: 8)
        let malformed = CKRecord(
            recordType: ProductivityCloudTransport.recordType,
            recordID: .init(recordName: self.event.recordName))
        ProductivityCloudTransport.write(self.event, to: malformed)
        malformed["tokens"] = NSNumber(value: 4.5)
        await cloud.installMalformed(malformed)
        let publisher = ProductivityPublisher(url: url, transport: cloud)
        publisher.setConsent(true)
        try await self.wait { publisher.isCollecting }
        #expect(publisher.submit([self.event, good]))
        try await self.wait { publisher.status.quarantined == 1 && publisher.status.pending == 0 }
        #expect(await cloud.delivered == [good])
        publisher.stop()
        #expect(publisher.status.quarantined == 0)
        let restarted = ProductivityPublisher(url: url, transport: cloud)
        restarted.start()
        try await self.wait { restarted.status.quarantined == 1 }
        let next = ProductivityFact.event(source: "claude", id: self.id, at: self.when, tokens: 8)
        #expect(restarted.submit([self.revoke, next]))
        try await self.wait { await cloud.delivered == [good, next] }
        #expect(await cloud.rejections == 1)
        #expect(restarted.status.quarantined == 1)
        restarted.setConsent(false)
        #expect(restarted.status.quarantined == 0)
    }

    @Test func `switch and restart preserve owner isolation and reject overlapping stale scans`() async throws {
        let url = self.url()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let cloud = StubCloud()
        let publisher = ProductivityPublisher(url: url, transport: cloud, retryBase: 0.01)
        await cloud.failNext(1000)
        publisher.setConsent(true)
        try await self.wait { publisher.isCollecting }
        let lease = try #require(publisher.collectionID)
        #expect(publisher.submit([self.event], ifCurrent: lease))
        try await self.wait { publisher.status.phase == .retrying }
        await cloud.setOwner("B")
        publisher.accountChanged()
        try await self.wait { publisher.status.phase == .accountChanged }
        #expect(!publisher.submit([self.event], ifCurrent: lease))
        publisher.stop()
        let restart = ProductivityPublisher(url: url, transport: cloud, retryBase: 0.01)
        restart.start()
        try await self.wait { restart.status.phase == .accountChanged }
        await cloud.setOwner("A")
        await cloud.failNext(1)
        restart.accountChanged()
        try await self.wait { await cloud.uploads == ["A"] }
        try await self.wait { restart.status.pending == 0 }
        restart.setConsent(false)
        await cloud.setOwner("B")
        restart.setConsent(true)
        try await self.wait { restart.isCollecting }
        #expect(!restart.submit([self.event], ifCurrent: lease))
        #expect(await cloud.uploads == ["A"])
        restart.setConsent(false)
        restart.start()
        #expect(restart.status.phase == .off)
    }

    private func wait(_ condition: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while await !condition() {
            guard ContinuousClock.now < end else { throw ProductivityError.transport }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private actor StubCloud: ProductivityTransport {
        private var owner = "A"
        private var fail = 0
        private var unavailable = false
        private var malformed: CKRecord?
        private(set) var rejections = 0
        private(set) var delivered: [ProductivityFact] = []
        private(set) var checks = 0
        private(set) var uploads: [String] = []

        func setOwner(_ owner: String) { self.owner = owner }
        func installMalformed(_ record: CKRecord) { self.malformed = record }
        func failNext(_ count: Int) { self.fail = count }
        func setUnavailable() { self.unavailable = true }
        func account() throws -> String {
            self.checks += 1
            if self.unavailable { throw ProductivityError.unavailable }
            return self.owner
        }

        func publish(_ facts: [ProductivityFact], owner: String) throws -> [ProductivityFact] {
            guard owner == self.owner else { throw ProductivityError.account }
            if self.fail > 0 { self.fail -= 1; throw ProductivityError.transport }
            if let malformed {
                let zone = malformed.recordID.zoneID
                var results: [CKRecord.ID: Result<CKRecord, Error>] = [:]
                for fact in facts {
                    let id = CKRecord.ID(recordName: fact.recordName, zoneID: zone)
                    results[id] = id == malformed.recordID ? .success(malformed) : .failure(CKError(.unknownItem))
                }
                do {
                    let (writes, joined) = try ProductivityCloudTransport.prepare(facts, zone: zone, existing: results)
                    self.delivered += try zip(writes, joined)
                        .map { try ProductivityCloudTransport.read($0, matching: $1) }
                    return joined
                } catch let error as MalformedProductivityRecords {
                    self.rejections += 1
                    throw error
                }
            }
            self.delivered += facts
            self.uploads.append(owner)
            return facts
        }
    }
}
#endif
