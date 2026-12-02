import Foundation

/// Opt-in, process-local publisher. Only the GUI host starts it. Source adapters may call `submit`
/// from any thread; it returns after an accepted batch has committed to local storage.
public enum ProductivityFeed {
    public struct Status: Sendable, Equatable {
        public enum Phase: String, Sendable {
            case off, checkingAccount, ready, retrying, accountChanged, backpressure, storageError, stopped, unavailable
        }

        public let phase: Phase
        public let pending: Int
        /// Permanently rejected remote records for the verified account; never included in delivered counts.
        public let quarantined: Int
    }

    #if os(macOS)
    private static let publisher = ProductivityPublisher.live()

    /// Resume an existing consent on app launch. Never opts in a new account.
    public static func start() { self.publisher.start() }

    /// Call only from explicit user consent/disable actions. Disable purges local pending data.
    public static func setConsent(_ enabled: Bool) { self.publisher.setConsent(enabled) }

    /// Application termination; retains consent and durable pending work for restart.
    public static func stop() { self.publisher.stop() }

    /// Local signature inspection only. Does not contact iCloud or query Keychain items.
    public static var isAvailable: Bool {
        ProductivityCloudTransport.hasEntitlements
    }

    public static var status: Status {
        self.publisher.status
    }

    public static var isCollecting: Bool {
        self.publisher.isCollecting
    }

    /// Capture before an asynchronous scan. Pass it back when submitting and only checkpoint a
    /// source cursor on `true`. A new account, stop, opt-out, or re-enable invalidates old scans.
    public static var collectionID: UUID? {
        self.publisher.collectionID
    }
    #else
    public static var isCollecting: Bool {
        false
    }

    public static var collectionID: UUID? {
        nil
    }
    #endif

    @discardableResult
    public static func submit(_ facts: [ProductivityFact], ifCurrent collectionID: UUID) -> Bool {
        #if os(macOS)
        self.publisher.submit(facts, ifCurrent: collectionID)
        #else
        false
        #endif
    }

    @discardableResult
    public static func submit(_ facts: [ProductivityFact]) -> Bool {
        #if os(macOS)
        self.publisher.submit(facts)
        #else
        false
        #endif
    }
}
