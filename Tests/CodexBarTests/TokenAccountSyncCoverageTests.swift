import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

/// Coverage pin — Fork's `SyncCoordinator.tokenBasedMultiAccountProviders`
/// MUST equal `TokenAccountSupportCatalog.allProviders` byte-for-byte.
///
/// Pre-Phase-G this list was hardcoded in `SyncCoordinator.swift` and
/// drifted behind catalog updates by 7 providers (openai, deepseek,
/// antigravity, manus, copilot, venice, stepfun) — every one of which
/// silently lost multi-account sync because Mac stopped pushing per-
/// account snapshots through the wire envelope. iOS displayed only the
/// active account; user discovered the gap by clicking into OpenAI on
/// iPhone and seeing only `admin-msxiao113` while Mac had both
/// `admin-msxiao113` and `admin-outlook` as switchable tabs.
///
/// This test catches the regression at build time: any upstream merge
/// that adds a new token-account provider (or any future fork change
/// that touches either side) fails the build unless both are in sync.
@MainActor
@Suite("Token-account sync coverage — catalog ⇔ SyncCoordinator")
struct TokenAccountSyncCoverageTests {
    @Test
    func `SyncCoordinator.tokenBasedMultiAccountProviders mirrors TokenAccountSupportCatalog.allProviders`() {
        let syncList = Set(SyncCoordinator.tokenBasedMultiAccountProvidersForTesting)
        let catalog = Set(TokenAccountSupportCatalog.allProviders)
        let missingFromSync = catalog.subtracting(syncList)
        let extraInSync = syncList.subtracting(catalog)
        // Providers in catalog but NOT in sync list silently lose
        // multi-account on iOS (Phase G regression class).
        #expect(missingFromSync.isEmpty, "Missing: \(missingFromSync.map(\.rawValue).sorted())")
        // Providers in sync list but NOT in catalog would crash on
        // fetch (no token-account support).
        #expect(extraInSync.isEmpty, "Extra: \(extraInSync.map(\.rawValue).sorted())")
    }

    @Test
    func `Catalog contains the 39 providers known through v0.88.3 (regression sentinel)`() {
        // v0.54.0 baseline — 29 providers in TokenAccountSupportCatalog.
        //   Phase G (v0.26.x) added the first 18: openai/claude/deepseek/
        //     antigravity/zai/cursor/opencode/opencodego/factory/minimax/
        //     manus/augment/ollama/abacus/mistral/copilot/venice/stepfun.
        //   v0.27.0 added 3 more: elevenlabs, groq, llmproxy (all API-key
        //     style providers).
        //   v0.36.1 added LiteLLM API-key token accounts; Poe/Chutes/Zed do
        //     not expose token-account catalog support.
        //   v0.39.0 added Qoder cookie-based token accounts.
        //   v0.59.0-v0.66.0 added seven more token-account providers.
        //   v0.87.0 removed Antigravity token accounts (upstream e33483b20): the Mac now
        //     reads the CLI's own quota sources and publishes one device record.
        // If this count changes (up or down), confirm the catalog change
        // was intentional. The set is deliberately listed verbatim — if
        // upstream renames or removes a provider, this test fails loudly
        // rather than silently shipping a regressed sync.
        let expected: Set = [
            "openai", "claude", "deepseek", "zai",
            "cursor", "opencode", "opencodego", "factory", "minimax",
            "manus", "augment", "ollama", "abacus", "mistral",
            "copilot", "venice", "stepfun",
            // v0.27.0 additions
            "elevenlabs", "groq", "llmproxy",
            // v0.36.1 additions
            "litellm",
            // v0.39.0 additions
            "qoder",
            // v0.42.0-v0.45.2 additions
            "openrouter", "sub2api", "neuralwatt", "deepinfra",
            // v0.49.0 addition
            "ibmbob",
            // v0.53.0 addition
            "grok",
            // v0.59.0-v0.66.0 additions
            "huggingface", "replicate", "typesafe", "bifrost",
            "doubao", "kimi", "hyper",
            // v0.67.0-v0.68.0 addition
            "aixy",
            // v0.73.0 addition: ClinePass labeled API-key accounts sync through the generic
            // token-account record key like the other API-key providers.
            "clinepass",
            // v0.82.0: saved Command Code subscription sessions use the same fan-out.
            "commandcode",
            // v0.88.3: WorkBuddy keeps several saved cookie accounts.
            "workbuddy",
        ]
        let actual = Set(TokenAccountSupportCatalog.allProviders.map(\.rawValue))
        let added = actual.subtracting(expected)
        let removed = expected.subtracting(actual)
        #expect(
            added.isEmpty,
            "Catalog gained providers since Phase G baseline (verify intent + bump expected set): \(added.sorted())")
        #expect(
            removed.isEmpty,
            "Catalog lost providers since Phase G baseline (verify upstream rename / removal): \(removed.sorted())")
    }

    @Test
    func `Catalog providers are ordered deterministically (stable sort by rawValue)`() {
        let providers = TokenAccountSupportCatalog.allProviders
        let raws = providers.map(\.rawValue)
        let sorted = raws.sorted()
        #expect(raws == sorted, "allProviders must be sorted by rawValue for determinism across launches")
    }
}
