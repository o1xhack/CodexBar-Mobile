import Foundation

/// Computes a stable identifier set for a provider snapshot, used by iOS
/// `CloudSyncReader.mergeSnapshots` to group snapshots from multiple Macs
/// into a single logical account card. See
/// `Research/019-account-identity-multi-version-merge.md` for the full
/// architecture.
///
/// **Discipline (load-bearing):**
/// - Identifiers are **additive**. Once an identifier scheme is published
///   for a provider in a release, it MUST keep being written for ≥3 minor
///   releases before removal. See `Research/019-account-identity-multi-version-merge.md`
///   §6.
/// - Identifiers are **opaque to iOS**. Format is `{providerID}:{scheme}:{value}`
///   but iOS does string-equality only — never parses. New schemes can be
///   added at any time.
/// - **Time-bounded values** (JWT exp, session tokens, refresh tokens)
///   MUST NEVER appear here. Only stable identifiers.
/// - **Group / shared aliases** (`team@company.com`, etc.) MUST NOT be
///   written. Only authenticated primary identifiers.
public enum AccountIdentityComputer {
    /// Maximum length of any single identifier string. Truncating beyond
    /// this is silent — the truncated value still groups across Macs that
    /// hit the same truncation, but warn in logs so we can fix the source.
    ///
    /// **Must equal** `AccountIdentityNormalize.maxAccountIdentifierLength`
    /// in `Shared/iCloud/AccountIdentityNormalize.swift` so iOS legacy-email
    /// synthesis truncates at the same point. A unit test
    /// (`AccountIdentityComputerTests.normalize_matches_iOSSharedNormalize`)
    /// pins this contract.
    public static let maxIdentifierLength = 256

    /// Compute the identifier set for a provider snapshot.
    ///
    /// Returns nil for providers that don't have a stable account model
    /// (most quota-only providers): the bridge/reader uses source-scoped
    /// record keys or its legacy identity fallback for those.
    ///
    /// Returns `[]` only when this provider DOES participate (Tier-A) but
    /// no identifier could be derived (e.g. user signed out, fetch failed).
    /// iOS treats `[]` like nil for grouping purposes.
    public static func compute(
        provider: UsageProvider,
        identity: ProviderIdentitySnapshot?) -> [String]?
    {
        switch provider {
        case .codex:
            self.codex(identity: identity)
        case .claude:
            self.claude(identity: identity)
        case .vertexai:
            self.vertexAI(identity: identity)
        case .aixy:
            self.aixy(identity: identity)
        case .siliconflow, .tripo, .googledeveloper, .trustedrouter, .morse,
             .opendesign, .soniox, .traecn, .abliteration, .chatbox,
             .zai, .gemini, .antigravity, .cursor, .opencode, .opencodego, .alibaba, .factory, .copilot, .devin,
             .minimax, .kilo, .kiro, .kimi, .augment, .jetbrains, .amp, .ollama, .synthetic,
             .openrouter, .warp, .perplexity, .abacus, .mistral,
             // Upstream 0.24–0.25.1 providers. Kept non-Tier-A for now —
             // iOS falls back to per-device legacy bucket. Promote to a
             // dedicated case (with stable identifier extraction) only
             // after we ship corresponding iOS render support and have a
             // real cross-Mac merge use case for that provider.
             .openai, .manus, .windsurf, .mimo, .doubao, .deepseek,
             .codebuff, .venice, .commandcode, .stepfun,
             // Upstream v0.26.0 new providers. Same rationale as above —
             // iOS 1.7 surfaces these via single-account cards; promote
             // to Tier-A only when cross-Mac merging is needed.
             .moonshot, .bedrock,
             // Upstream v0.27.0 new providers. iOS 1.8 surfaces these
             // via single-account cards. Promote to Tier-A only if a
             // user files a cross-Mac merging request for them.
             .grok, .groq, .elevenlabs, .deepgram, .llmproxy,
             // Upstream v0.28.0–v0.29.0 new providers. iOS 1.9 surfaces
             // these via single-account cards. Promote to Tier-A only if a
             // user files a cross-Mac merging request for them.
             .azureopenai, .alibabatokenplan, .t3chat,
             // Upstream v0.36.0–v0.36.1 new providers. iOS 1.13 surfaces
             // these via generic single-account cards and push subscriptions;
             // promote only when cross-Mac merging has a stable account ID.
             .zed, .litellm, .poe, .chutes,
             // Upstream v0.38.0–v0.39.0 new providers. iOS 1.17 surfaces
             // these via generic single-account cards and push subscriptions;
             // promote only when cross-Mac merging has a stable account ID.
             .sakana, .qoder, .clawrouter,
             // Upstream v0.42.0-v0.45.2 providers. Their generic identity,
             // quota, balance and cost data can sync without promoting a
             // provider to Tier-A. Keep per-device fallback until a stable
             // cross-Mac account identifier is available.
             .clinepass, .deepinfra, .neuralwatt, .longcat, .sub2api,
             .wayfinder, .zenmux, .aiand,
             // Upstream v0.46.0-v0.47.0 providers. The mobile bridge carries
             // their usage and display identity, but none exposes a proven
             // stable cross-Mac account identifier yet.
             .qwencloud, .zoommate, .xai, .notion, .fireworks, .ibmbob,
             // v0.59–v0.66 providers remain per-device until a stable account
             // identifier is proven across Macs and exposed by the iOS bridge.
             .bifrost, .helmcode, .nous, .muse, .coderabbit, .replicate,
             .huggingface, .pi, .v0, .typesafe, .hyper, .gitkraken,
             .devpass, .atlascloud, .vercel, .llmman,
             // Upstream v0.67.0 Raycast and xKiro expose quota data but no
             // stable cross-Mac account identifier used by the mobile merger.
             .raycast, .xkiro,
             // Upstream v0.71-v0.72 browser-session providers stay per-device
             // until a cross-Mac account identifier is proven.
             .museai, .lithosai, .workbuddy,
             // Upstream v0.73.0 new provider; single-account card on iOS.
             .langdock,
             // Upstream v0.74.0 API-key / console-session providers expose no
             // cross-Mac account identifier used by the mobile merger.
             .xapi, .tavily, .linkup, .tinyapi, .exa, .cosmic, .aerostack,
             .sailresearch, .sofya,
             // Upstream v0.75.0–v0.77.0 providers use no Tier-A extraction here.
             // The bridge supplies source-scoped record keys, including Munito organization IDs.
             .fal, .flora, .parallel, .claudeplatform, .futureagi, .munito,
             // Upstream v0.88 providers report no verified cross-Mac account identifier.
             .meshy, .higgsfield, .googleaiultra, .lumo:
            // Source-scoped record keys may still provide a stable identity in
            // the bridge. Do not synthesize cross-Mac aliases from editable labels.
            // Add Tier-A extraction here only for a verified account contract.
            nil
        }
    }

    // MARK: - Per-provider identifier extraction

    private static func codex(identity: ProviderIdentitySnapshot?) -> [String]? {
        guard let identity else { return [] }
        var ids: [String] = []
        // Primary: organization ID. Stable across email changes, IdP swaps.
        if let normalized = Self.normalize(identity.accountOrganization) {
            ids.append("codex:account:\(normalized)")
        }
        // Secondary: email. Less stable but useful for transitional
        // grouping (Mac without org-id can still merge via email).
        if identity.accountEmailIsFallbackLabel != true,
           let normalized = Self.normalize(identity.accountEmail)
        {
            ids.append("codex:email:\(normalized)")
        }
        return ids
    }

    private static func claude(identity: ProviderIdentitySnapshot?) -> [String]? {
        guard let identity else { return [] }
        var ids: [String] = []
        // Primary: organization ID (Anthropic Team / Enterprise org).
        // For consumer plans this is often nil — falls back to email.
        if let normalized = Self.normalize(identity.accountOrganization) {
            ids.append("claude:account:\(normalized)")
        }
        // Secondary: email. For consumer Claude OAuth this is the only
        // stable handle we have today. Future work may add the OAuth
        // `sub` claim as a third identifier (Research/019 §4.2).
        if identity.accountEmailIsFallbackLabel != true,
           let normalized = Self.normalize(identity.accountEmail)
        {
            ids.append("claude:email:\(normalized)")
        }
        return ids
    }

    private static func vertexAI(identity: ProviderIdentitySnapshot?) -> [String]? {
        guard let identity else { return [] }
        var ids: [String] = []
        // Primary: GCP project / org identifier.
        if let normalized = Self.normalize(identity.accountOrganization) {
            ids.append("vertexai:project:\(normalized)")
        }
        // Secondary: GCP user account email.
        if identity.accountEmailIsFallbackLabel != true,
           let normalized = Self.normalize(identity.accountEmail)
        {
            ids.append("vertexai:email:\(normalized)")
        }
        return ids
    }

    /// Aixy reports key-scoped usage and returns the stable server key ID.
    /// The same project-scoped API key therefore merges across Macs, while
    /// separate keys stay separate even when they belong to one project.
    private static func aixy(identity: ProviderIdentitySnapshot?) -> [String]? {
        guard let identity else { return [] }
        guard let keyID = Self.normalizeOpaque(identity.accountID) else { return [] }
        return ["aixy:key:\(keyID)"]
    }

    // MARK: - Normalization

    /// Apply the shared account-identity normalization rules from Research/019 §4.4:
    /// - lowercase
    /// - Unicode NFC
    /// - trim whitespace
    /// - URL-percent-encode the value (safe across `:` / `|` / `/` etc.)
    /// - skip empty / whitespace-only
    /// - cap at `maxIdentifierLength` bytes
    ///
    /// **Mirrors `AccountIdentityNormalize.normalize`** in Shared/ —
    /// iOS uses that copy to synthesize the legacy-email fallback so
    /// it lands on the SAME bytes Mac writes for `codex:email:...` etc.
    /// If you change this, change Shared/ too. A unit test pins them.
    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        let nfc = lowered.precomposedStringWithCanonicalMapping
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: ":|/"))
        guard let encoded = nfc.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        if encoded.count > Self.maxIdentifierLength {
            return String(encoded.prefix(Self.maxIdentifierLength))
        }
        return encoded
    }

    /// Provider-issued opaque IDs may be case-sensitive (Aixy key IDs are an
    /// example). Preserve their case while applying NFC, escaping, and length
    /// limits; see the Aixy extension in Research/019 §4.2 and §4.4.
    private static func normalizeOpaque(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let nfc = trimmed.precomposedStringWithCanonicalMapping
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: ":|/"))
        guard let encoded = nfc.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        if encoded.count > Self.maxIdentifierLength {
            return String(encoded.prefix(Self.maxIdentifierLength))
        }
        return encoded
    }
}
