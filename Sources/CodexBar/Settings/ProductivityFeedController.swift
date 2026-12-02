import CodexBarCore
import Foundation

/// Only explicit UI interaction may bind a new account. Startup and developer-mode changes
/// can resume an existing binding, never grant consent on the user's behalf.
@MainActor
final class ProductivityFeedController {
    private let resume: () -> Void
    private let consent: (Bool) -> Void
    private let suspend: () -> Void
    private let collectionID: () -> UUID?
    private let waitingForAccount: () -> Bool
    private let needsReplay: (UUID) -> Bool
    private let plan: () -> ProductivityNativeCollector.Plan
    private let collect: (ProductivityNativeCollector, UUID, Bool, ProductivityNativeCollector.Plan) async throws
        -> Void
    private var native: (generation: UUID, collector: ProductivityNativeCollector)?
    private var completed: UUID?
    private var active = false
    private var task: Task<Void, Never>?
    private var pending = false
    private var forced = false

    init(
        resume: @escaping () -> Void = ProductivityFeed.start,
        consent: @escaping (Bool) -> Void = ProductivityFeed.setConsent,
        suspend: @escaping () -> Void = ProductivityFeed.stop,
        collectionID: @escaping () -> UUID? = { ProductivityFeed.collectionID },
        waitingForAccount: @escaping () -> Bool = {
            let phase = ProductivityFeed.status.phase
            return phase == .checkingAccount || phase == .retrying
        },
        needsReplay: @escaping (UUID) -> Bool = ProductivityNativeSources.needsReplay,
        plan: @escaping () -> ProductivityNativeCollector.Plan = { .init() },
        collect: @escaping (ProductivityNativeCollector, UUID, Bool, ProductivityNativeCollector.Plan) async throws
            -> Void = {
                try await $0.collect(generation: $1, replay: $2, plan: $3)
            })
    {
        self.resume = resume
        self.consent = consent
        self.suspend = suspend
        self.collectionID = collectionID
        self.waitingForAccount = waitingForAccount
        self.needsReplay = needsReplay
        self.plan = plan
        self.collect = collect
    }

    func apply(saved: Bool, visible: Bool, explicit: Bool = false) {
        if explicit, !saved {
            self.cancel()
            self.consent(false)
        } else if saved, visible {
            guard !self.active else { return }
            self.active = true
            if explicit { self.consent(true) } else { self.resume() }
            self.refresh()
        } else {
            self.stop()
        }
    }

    func stop() {
        guard self.active else { return }
        self.cancel()
        self.suspend()
    }

    private func cancel() {
        self.active = false
        self.pending = false
        self.forced = false
        self.native = nil
        self.completed = nil
        self.task?.cancel()
    }

    func refresh(forceBackfill: Bool = false) {
        guard self.active else { return }
        // An opt-in can be the only consumer of local logs. Even ordinary refreshes must
        // schedule incremental work; the plan excludes scopes already owned by cost scans.
        self.forced = self.forced || forceBackfill
        self.pending = true
        guard self.task == nil else { return }
        self.task = Task {
            var delay = 1
            while self.pending, !Task.isCancelled {
                if let generation = self.collectionID() {
                    self.pending = false
                    let replay = self.forced || generation != self.completed || self.needsReplay(generation)
                    self.forced = false
                    do {
                        let collector = self.native
                            .flatMap { $0.generation == generation ? $0.collector : nil } ??
                            ProductivityNativeCollector()
                        self.native = (generation, collector)
                        try await self.collect(collector, generation, replay, self.plan())
                        if !Task.isCancelled { self.completed = generation }
                    } catch {
                        self.completed = nil // Retry on the next refresh; don't spin on a bad source.
                    }
                } else if self.waitingForAccount() {
                    // Account checks or temporary unavailability can outlive the initial refresh.
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(delay * 2, 60)
                } else {
                    // A changed account or missing entitlement needs user action, not polling.
                    // Recheck in case identification finished between the two publisher reads.
                    self.pending = self.collectionID() != nil
                }
            }
            self.task = nil
            // A rapid off/on waits for the prior run to unwind before scanning again.
            if self.pending { self.refresh() }
        }
    }
}
