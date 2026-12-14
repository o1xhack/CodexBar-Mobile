import Foundation
import Testing
@testable import CodexBar

@MainActor
struct ProductivityFeedControllerTests {
    @MainActor
    private final class Spy {
        var calls: [String] = []
        var generation = UUID()
        var collecting = false
        var failBackfill = false
        var needsReplay = false
        var checks = 0

        func controller() -> ProductivityFeedController {
            ProductivityFeedController(
                resume: { self.calls.append("resume") },
                consent: { self.calls.append($0 ? "allow" : "revoke") },
                suspend: { self.calls.append("stop") },
                collectionID: {
                    self.checks += 1
                    return self.collecting ? self.generation : nil
                },
                waitingForAccount: { true },
                needsReplay: { _ in self.needsReplay },
                collect: { _, _, replay, _ in
                    self.calls.append(replay ? "backfill" : "incremental")
                    if self.failBackfill { throw CancellationError() }
                })
        }
    }

    @Test
    func `off or hidden does not touch the publisher or check for source data`() async {
        let spy = Spy()
        let controller = spy.controller()
        controller.apply(saved: false, visible: true)
        controller.apply(saved: true, visible: false)
        controller.refresh()
        controller.stop()
        await Task.yield()
        #expect(spy.calls.isEmpty)
        #expect(spy.checks == 0)
    }

    @Test
    func `restoration only resumes the pinned account and waits for collection readiness`() async throws {
        let spy = Spy()
        let controller = spy.controller()
        controller.apply(saved: true, visible: true)
        defer { controller.stop() }
        try await Self.wait { spy.checks > 0 }
        #expect(spy.calls == ["resume"])
        spy.collecting = true
        try await Self.wait { spy.calls.contains("backfill") }
        controller.refresh()
        try await Self.wait { spy.calls.count == 3 }
        #expect(spy.calls == ["resume", "backfill", "incremental"])
        controller.refresh(forceBackfill: true)
        try await Self.wait { spy.calls.count == 4 }
        controller.apply(saved: true, visible: false)
        controller.apply(saved: true, visible: true)
        controller.stop()
        #expect(spy.calls == ["resume", "backfill", "incremental", "backfill", "stop", "resume", "stop"])
    }

    @Test
    func `explicit disable revokes and cancels backfill while waiting for an account`() async throws {
        let spy = Spy()
        let controller = spy.controller()
        controller.apply(saved: true, visible: true, explicit: true)
        try await Self.wait { spy.checks > 0 }
        controller.apply(saved: false, visible: true, explicit: true)
        spy.collecting = true
        controller.refresh()
        await Task.yield()
        #expect(spy.calls == ["allow", "revoke"])
    }

    @Test
    func `automatic refresh retries failed replay and catches up a new collection epoch`() async throws {
        let spy = Spy()
        spy.collecting = true
        spy.failBackfill = true
        let controller = spy.controller()
        controller.apply(saved: true, visible: true)
        defer { controller.stop() }
        try await Self.wait { spy.calls.count == 2 }
        spy.failBackfill = false
        controller.refresh()
        try await Self.wait { spy.calls.count == 3 }
        spy.generation = UUID()
        controller.refresh()
        try await Self.wait { spy.calls.count == 4 }
        spy.needsReplay = true
        controller.refresh()
        try await Self.wait { spy.calls.count == 5 }
        #expect(spy.calls == ["resume", "backfill", "backfill", "backfill", "backfill"])
    }

    private static func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }
}
