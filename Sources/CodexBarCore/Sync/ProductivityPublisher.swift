#if os(macOS)
import CloudKit
import CryptoKit
import Foundation

/// A single GUI writer. The lock protects lifecycle, queue and checkpoint transactions; cloud
/// requests and retry sleeps never hold it. No disk or CloudKit access in init or off-state submit.
final class ProductivityPublisher: @unchecked Sendable {
    typealias Phase = ProductivityFeed.Status.Phase
    private let lock = NSLock()
    private let url: URL
    private let transport: any ProductivityTransport
    private let retryBase: Double
    private var db: ProductivityOutbox?
    private var phase: Phase = .off
    private var pending = 0
    private var quarantined = 0
    private var generation = UUID()
    private var owner: String?
    private var pin: String?
    private var task: Task<Void, Never>?
    private var observer: NSObjectProtocol?

    static func live() -> ProductivityPublisher {
        let url = URL.applicationSupportDirectory.appending(path: "CodexBar/ProductivityV1/outbox.sqlite")
        return ProductivityPublisher(url: url, transport: ProductivityCloudTransport())
    }

    init(url: URL, transport: any ProductivityTransport, retryBase: Double = 2) {
        self.url = url
        self.transport = transport
        self.retryBase = retryBase
    }

    var status: ProductivityFeed.Status {
        self.lock.withLock { .init(phase: self.phase, pending: self.pending, quarantined: self.quarantined) }
    }

    var collectionID: UUID? {
        self.lock.withLock { self.owner == nil ? nil : self.generation }
    }

    var isCollecting: Bool {
        self.collectionID != nil
    }

    func start() {
        self.lock.withLock {
            guard self.owner == nil, self.task == nil else { return }
            self.beginLocked(allowNew: false)
        }
    }

    func setConsent(_ enabled: Bool) {
        self.lock.withLock {
            if enabled {
                guard self.owner == nil, self.task == nil else { return }
                self.beginLocked(allowNew: true)
            } else {
                self.resetLocked(.off)
                do {
                    if FileManager.default.fileExists(atPath: self.url.path) { try self.openLocked().disable() }
                    self.db = nil
                    self.pending = 0
                } catch { self.phase = .storageError }
            }
        }
    }

    func stop() { self.lock.withLock { self.resetLocked(.stopped) } }

    private func openLocked() throws -> ProductivityOutbox {
        if let db { return db }
        let db = try ProductivityOutbox(url: self.url)
        self.db = db
        return db
    }

    private func resetLocked(_ phase: Phase) {
        self.generation = UUID()
        self.task?.cancel()
        self.task = nil
        self.owner = nil
        self.pin = nil
        self.pending = 0 // Do not expose the previous account's queue count while unbound.
        self.quarantined = 0
        self.phase = phase
    }

    private func beginLocked(allowNew: Bool) {
        self.resetLocked(.checkingAccount)
        if !allowNew {
            do {
                guard FileManager.default.fileExists(atPath: self.url.path), try self.openLocked().pin != nil else {
                    self.phase = .off
                    return
                }
            } catch { self.phase = .storageError; return }
        }
        if self.observer == nil {
            let center = NotificationCenter.default
            self.observer = center.addObserver(forName: .CKAccountChanged, object: nil, queue: nil) { [weak self] _ in
                self?.accountChanged()
            }
        }
        let epoch = self.generation
        self.task = Task { await self.identify(epoch, allowNew: allowNew) }
    }

    func accountChanged() {
        self.lock.withLock {
            // In particular, a disk error while disabling must not allow a notification to
            // resurrect the old consent. An active writer always invalidates its collection ID.
            guard self.owner != nil || [.checkingAccount, .retrying, .accountChanged].contains(self.phase)
            else { return }
            self.beginLocked(allowNew: false)
        }
    }

    private func identify(_ epoch: UUID, allowNew: Bool) async {
        var delay = self.retryBase
        while !Task.isCancelled {
            do {
                let owner = try await self.transport.account()
                guard !owner.isEmpty, owner != CKCurrentUserDefaultName else { throw ProductivityError.account }
                let pin = SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
                try self.lock.withLock {
                    guard self.generation == epoch else { throw CancellationError() }
                    let db = try self.openLocked()
                    let existing = try db.pin
                    if !allowNew || existing != nil {
                        guard existing == pin else { throw ProductivityError.account }
                    } else { try db.authorize(pin) }
                    self.pending = try db.pending
                    self.quarantined = try db.quarantined
                    self.pin = pin
                    self.owner = owner
                    self.phase = .ready
                }
                await self.drain(epoch, owner: owner, pin: pin)
                return
            } catch {
                let retry = self.lock.withLock {
                    guard self.generation == epoch else { return false }
                    if (error as? ProductivityError) == .unavailable {
                        self.resetLocked(.unavailable)
                        return false
                    }
                    if let failure = error as? ProductivityError, failure == .storage {
                        self.resetLocked(.storageError)
                        return false
                    }
                    // Never defer a new consent until an unknown, later account becomes available.
                    if allowNew || (error as? ProductivityError) == .account {
                        self.resetLocked(.accountChanged)
                        return false
                    }
                    self.phase = .retrying
                    return true
                }
                guard retry else { return }
                try? await Task.sleep(for: .seconds(Self.delay(for: error, backoff: delay)))
                delay = min(delay * 2, 300)
            }
        }
    }

    func submit(_ facts: [ProductivityFact], ifCurrent epoch: UUID? = nil) -> Bool {
        self.lock.withLock {
            guard let owner, let pin, let db, epoch == nil || epoch == self.generation else { return false }
            do {
                try db.submit(facts, pin: pin)
                self.pending = try db.pending
                if self.task == nil, self.pending > 0 {
                    let id = self.generation
                    self.task = Task { await self.drain(id, owner: owner, pin: pin) }
                }
                return true
            } catch {
                self.phase = (error as? ProductivityError) == .backpressure ? .backpressure : .storageError
                return false
            }
        }
    }

    private func drain(_ epoch: UUID, owner: String, pin: String) async {
        var delay = self.retryBase
        while !Task.isCancelled {
            do {
                let facts: [ProductivityFact] = try self.lock.withLock {
                    guard self.generation == epoch, let db else { throw CancellationError() }
                    let batch = try db.batch()
                    if batch.isEmpty { self.task = nil; self.phase = .ready }
                    return batch
                }
                guard !facts.isEmpty else { return }
                let saved: [ProductivityFact]
                do { saved = try await self.transport.publish(facts, owner: owner)
                } catch let bad as MalformedProductivityRecords {
                    guard !bad.names.isEmpty, bad.names.isSubset(of: Set(facts.map(\.recordName))) else {
                        throw ProductivityError.transport
                    }
                    try self.lock.withLock {
                        guard self.generation == epoch, let db else { throw CancellationError() }
                        try db.quarantine(bad.names, pin: pin)
                        self.quarantined = try db.quarantined
                        self.pending = try db.pending
                    }
                    continue
                }
                try self.lock.withLock {
                    guard self.generation == epoch, let db else { throw CancellationError() }
                    try db.acknowledge(saved, pin: pin)
                    self.pending = try db.pending
                    self.phase = .ready
                }
                delay = self.retryBase
            } catch {
                let retry = self.lock.withLock {
                    guard self.generation == epoch else { return false }
                    if (error as? ProductivityError) == .account || (error as? CKError)?.code == .notAuthenticated {
                        self.resetLocked(.accountChanged)
                        return false
                    }
                    self.phase = .retrying
                    return true
                }
                guard retry else { return }
                try? await Task.sleep(for: .seconds(Self.delay(for: error, backoff: delay)))
                delay = min(delay * 2, 300)
            }
        }
    }

    private static func delay(for error: Error, backoff: Double) -> Double {
        max(backoff, (error as? CKError)?.retryAfterSeconds ?? 0)
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        self.task?.cancel()
    }
}
#endif
