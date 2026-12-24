// swiftlint:disable type_body_length
// The vendored pricing table is kept as one enum so parser-version and hash
// invalidation continue to cover a single auditable source of truth.
import Foundation

enum CostUsagePricing {
    private static let codexPriorityInputTokenLimit = 272_000
    static let codexUnattributedModel = "unknown"

    struct CodexPricing {
        let inputCostPerToken: Double
        let outputCostPerToken: Double
        let cacheReadInputCostPerToken: Double?
        /// Optional cache-write (cache creation) rate. When nil, write tokens are billed at the
        /// uncached input rate (legacy Codex folding behavior).
        let cacheWriteInputCostPerToken: Double?
        let displayLabel: String?

        let thresholdTokens: Int?
        let inputCostPerTokenAboveThreshold: Double?
        let outputCostPerTokenAboveThreshold: Double?
        let cacheReadInputCostPerTokenAboveThreshold: Double?
        let cacheWriteInputCostPerTokenAboveThreshold: Double?

        init(
            inputCostPerToken: Double,
            outputCostPerToken: Double,
            cacheReadInputCostPerToken: Double?,
            displayLabel: String? = nil,
            cacheWriteInputCostPerToken: Double? = nil,
            thresholdTokens: Int? = nil,
            inputCostPerTokenAboveThreshold: Double? = nil,
            outputCostPerTokenAboveThreshold: Double? = nil,
            cacheReadInputCostPerTokenAboveThreshold: Double? = nil,
            cacheWriteInputCostPerTokenAboveThreshold: Double? = nil)
        {
            self.inputCostPerToken = inputCostPerToken
            self.outputCostPerToken = outputCostPerToken
            self.cacheReadInputCostPerToken = cacheReadInputCostPerToken
            self.cacheWriteInputCostPerToken = cacheWriteInputCostPerToken
            self.displayLabel = displayLabel
            self.thresholdTokens = thresholdTokens
            self.inputCostPerTokenAboveThreshold = inputCostPerTokenAboveThreshold
            self.outputCostPerTokenAboveThreshold = outputCostPerTokenAboveThreshold
            self.cacheReadInputCostPerTokenAboveThreshold = cacheReadInputCostPerTokenAboveThreshold
            self.cacheWriteInputCostPerTokenAboveThreshold = cacheWriteInputCostPerTokenAboveThreshold
        }
    }

    private static func longContextPricing(
        input: Double,
        cached: Double? = nil,
        write: Double? = nil,
        output: (standard: Double, long: Double)) -> CodexPricing
    {
        CodexPricing(
            inputCostPerToken: input,
            outputCostPerToken: output.standard,
            cacheReadInputCostPerToken: cached,
            cacheWriteInputCostPerToken: write,
            thresholdTokens: 272_000,
            inputCostPerTokenAboveThreshold: input * 2,
            outputCostPerTokenAboveThreshold: output.long,
            cacheReadInputCostPerTokenAboveThreshold: cached.map { $0 * 2 },
            cacheWriteInputCostPerTokenAboveThreshold: write.map { $0 * 2 })
    }

    static func codexLongContextThreshold(model: String) -> Int? {
        self.codex[self.normalizeCodexModel(model)]?.thresholdTokens
    }

    struct ClaudePricing {
        let inputCostPerToken: Double
        let outputCostPerToken: Double
        let cacheCreationInputCostPerToken: Double
        let cacheReadInputCostPerToken: Double

        let thresholdTokens: Int?
        let inputCostPerTokenAboveThreshold: Double?
        let outputCostPerTokenAboveThreshold: Double?
        let cacheCreationInputCostPerTokenAboveThreshold: Double?
        let cacheReadInputCostPerTokenAboveThreshold: Double?
    }

    struct ClaudeCostTokens {
        let input: Int
        let cacheRead: Int
        let cacheCreation: Int
        let cacheCreation1h: Int
        let output: Int
    }

    private static let codex: [String: CodexPricing] = [
        "gpt-5": CodexPricing(
            inputCostPerToken: 1.25e-6,
            outputCostPerToken: 1e-5,
            cacheReadInputCostPerToken: 1.25e-7),
        "gpt-5-codex": CodexPricing(
            inputCostPerToken: 1.25e-6,
            outputCostPerToken: 1e-5,
            cacheReadInputCostPerToken: 1.25e-7),
        "gpt-5-mini": CodexPricing(
            inputCostPerToken: 2.5e-7,
            outputCostPerToken: 2e-6,
            cacheReadInputCostPerToken: 2.5e-8),
        "gpt-5-nano": CodexPricing(
            inputCostPerToken: 5e-8,
            outputCostPerToken: 4e-7,
            cacheReadInputCostPerToken: 5e-9),
        "gpt-5-pro": CodexPricing(
            inputCostPerToken: 1.5e-5,
            outputCostPerToken: 1.2e-4,
            cacheReadInputCostPerToken: nil),
        "gpt-5.1": CodexPricing(
            inputCostPerToken: 1.25e-6,
            outputCostPerToken: 1e-5,
            cacheReadInputCostPerToken: 1.25e-7),
        "gpt-5.1-codex": CodexPricing(
            inputCostPerToken: 1.25e-6,
            outputCostPerToken: 1e-5,
            cacheReadInputCostPerToken: 1.25e-7),
        "gpt-5.1-codex-max": CodexPricing(
            inputCostPerToken: 1.25e-6,
            outputCostPerToken: 1e-5,
            cacheReadInputCostPerToken: 1.25e-7),
        "gpt-5.1-codex-mini": CodexPricing(
            inputCostPerToken: 2.5e-7,
            outputCostPerToken: 2e-6,
            cacheReadInputCostPerToken: 2.5e-8),
        "gpt-5.2": CodexPricing(
            inputCostPerToken: 1.75e-6,
            outputCostPerToken: 1.4e-5,
            cacheReadInputCostPerToken: 1.75e-7),
        "gpt-5.2-codex": CodexPricing(
            inputCostPerToken: 1.75e-6,
            outputCostPerToken: 1.4e-5,
            cacheReadInputCostPerToken: 1.75e-7),
        "gpt-5.2-pro": CodexPricing(
            inputCostPerToken: 2.1e-5,
            outputCostPerToken: 1.68e-4,
            cacheReadInputCostPerToken: nil),
        "gpt-5.3-codex": CodexPricing(
            inputCostPerToken: 1.75e-6,
            outputCostPerToken: 1.4e-5,
            cacheReadInputCostPerToken: 1.75e-7),
        "gpt-5.3-codex-spark": CodexPricing(
            inputCostPerToken: 0,
            outputCostPerToken: 0,
            cacheReadInputCostPerToken: 0,
            displayLabel: "Research Preview"),
        "gpt-5.4": Self.longContextPricing(input: 2.5e-6, cached: 2.5e-7, output: (1.5e-5, 2.25e-5)),
        "gpt-5.4-mini": CodexPricing(
            inputCostPerToken: 7.5e-7,
            outputCostPerToken: 4.5e-6,
            cacheReadInputCostPerToken: 7.5e-8),
        "gpt-5.4-nano": CodexPricing(
            inputCostPerToken: 2e-7,
            outputCostPerToken: 1.25e-6,
            cacheReadInputCostPerToken: 2e-8),
        "gpt-5.4-pro": Self.longContextPricing(input: 3e-5, output: (1.8e-4, 2.7e-4)),
        "gpt-5.5": Self.longContextPricing(input: 5e-6, cached: 5e-7, output: (3e-5, 4.5e-5)),
        "gpt-5.5-pro": Self.longContextPricing(input: 3e-5, output: (1.8e-4, 2.7e-4)),
        // https://developers.openai.com/api/docs/models/gpt-6-astra and /api/docs/pricing.
        // The full request switches to long-context rates above 272K input tokens, including Fast mode.
        "gpt-6-astra": Self.longContextPricing(input: 1e-5, cached: 1e-6, write: 1.25e-5, output: (5e-5, 7.5e-5)),
        "gpt-6.1-sol": Self.longContextPricing(input: 2e-6, cached: 1e-7, write: 2.5e-6, output: (1e-5, 1.5e-5)),
        "gpt-6.1-terra": Self.longContextPricing(input: 1e-6, cached: 5e-8, write: 1.25e-6, output: (5e-6, 7.5e-6)),
        "gpt-6-sol": Self.longContextPricing(input: 2e-6, cached: 2e-7, write: 2.5e-6, output: (1e-5, 1.5e-5)),
        "gpt-6-luna": Self.longContextPricing(input: 1e-7, cached: 1e-8, write: 1.25e-7, output: (5e-7, 7.5e-7)),
        "gpt-6.2-astra": Self.longContextPricing(
            input: 8e-6, cached: 4e-7, write: 1e-5, output: (4e-5, 6e-5)),
        "gpt-6.3-astra": Self.longContextPricing(
            input: 8e-6, cached: 4e-7, write: 1e-5, output: (4e-5, 6e-5)),
        "gpt-6.2-sol": Self.longContextPricing(
            input: 2e-6, cached: 1e-7, write: 2.5e-6, output: (1e-5, 1.5e-5)),
        // GPT-5.6 Sol/Terra/Luna (OpenAI pricing page + model cards).
        // Long context: prompts with >272K input tokens are 2x input / 1.5x output for the full
        // request. Cache writes: 1.25x uncached input. API Fast support and multipliers are applied
        // separately after Standard pricing resolves from models.dev or this bundled fallback.
        // Sol was repriced from $5/$30 to $4/$20 on 2026-08-21.
        "gpt-5.6-sol": Self.longContextPricing(
            input: 4e-6, cached: 4e-7, write: 5e-6, output: (2e-5, 3e-5)),
        "gpt-5.6-terra": Self.longContextPricing(
            input: 2e-6, cached: 2e-7, write: 2.5e-6, output: (1.2e-5, 1.8e-5)),
        "gpt-5.6-luna": Self.longContextPricing(
            input: 2e-7, cached: 2e-8, write: 2.5e-7, output: (1.2e-6, 1.8e-6)),
        // Daybreak Cyber models (OpenAI pricing page). No long-context tier is published, and
        // gpt-5.5-cyber lists no cache-write rate.
        "gpt-5.6-cyber": CodexPricing(
            inputCostPerToken: 1.25e-5,
            outputCostPerToken: 7.5e-5,
            cacheReadInputCostPerToken: 1.25e-6,
            cacheWriteInputCostPerToken: 1.5625e-5),
        "gpt-5.5-cyber": CodexPricing(
            inputCostPerToken: 1.25e-5,
            outputCostPerToken: 7.5e-5,
            cacheReadInputCostPerToken: 1.25e-6),
    ]

    static func codexBuiltInPricingFingerprint() -> String {
        var parts = [
            "priorityInputTokenLimit=\(self.codexPriorityInputTokenLimit)",
            "fastPricingDefinition=api-fast-usd-v1",
            "ultrafastPricingDefinition=api-ultrafast-usd-v1-2027-03-01-pacific",
        ]
        for model in self.codex.keys.sorted() {
            guard let pricing = self.codex[model] else { continue }
            parts.append([
                "model=\(model)",
                self.optionalPricingFingerprint(pricing.inputCostPerToken),
                self.optionalPricingFingerprint(pricing.outputCostPerToken),
                self.optionalPricingFingerprint(pricing.cacheReadInputCostPerToken),
                self.optionalPricingFingerprint(pricing.cacheWriteInputCostPerToken),
                pricing.displayLabel ?? "nil",
                pricing.thresholdTokens.map(String.init) ?? "nil",
                self.optionalPricingFingerprint(pricing.inputCostPerTokenAboveThreshold),
                self.optionalPricingFingerprint(pricing.outputCostPerTokenAboveThreshold),
                self.optionalPricingFingerprint(pricing.cacheReadInputCostPerTokenAboveThreshold),
                self.optionalPricingFingerprint(pricing.cacheWriteInputCostPerTokenAboveThreshold),
                self.optionalPricingFingerprint(self.codexAPIFastMultiplier(model: model)),
                "fastLongContext=\(self.codexAPIFastAllowsLongContext(model: model))",
            ].joined(separator: "|"))
        }
        return parts.joined(separator: "\n")
    }

    static func optionalPricingFingerprint(_ value: Double?) -> String {
        guard let value else { return "nil" }
        return String(format: "%.17g", value)
    }

    private static let claude: [String: ClaudePricing] = [
        "claude-fable-5": ClaudePricing(
            inputCostPerToken: 1e-5,
            outputCostPerToken: 5e-5,
            cacheCreationInputCostPerToken: 1.25e-5,
            cacheReadInputCostPerToken: 1e-6,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-haiku-4-5-20251001": ClaudePricing(
            inputCostPerToken: 1e-6,
            outputCostPerToken: 5e-6,
            cacheCreationInputCostPerToken: 1.25e-6,
            cacheReadInputCostPerToken: 1e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-haiku-4-5": ClaudePricing(
            inputCostPerToken: 1e-6,
            outputCostPerToken: 5e-6,
            cacheCreationInputCostPerToken: 1.25e-6,
            cacheReadInputCostPerToken: 1e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        // Mythos is served to verified organizations only and is absent from the models.dev
        // anthropic catalog. Rates: https://platform.claude.com/docs/en/about-claude/pricing
        "claude-mythos-5": ClaudePricing(
            inputCostPerToken: 1e-5,
            outputCostPerToken: 5e-5,
            cacheCreationInputCostPerToken: 1.25e-5,
            cacheReadInputCostPerToken: 1e-6,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-mythos-5-1": ClaudePricing(
            inputCostPerToken: 1e-5,
            outputCostPerToken: 5e-5,
            cacheCreationInputCostPerToken: 1.25e-5,
            cacheReadInputCostPerToken: 2.5e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-mythos-5-2": ClaudePricing(
            inputCostPerToken: 8e-6,
            outputCostPerToken: 4e-5,
            cacheCreationInputCostPerToken: 1e-5,
            cacheReadInputCostPerToken: 2e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-opus-4-5-20251101": ClaudePricing(
            inputCostPerToken: 5e-6,
            outputCostPerToken: 2.5e-5,
            cacheCreationInputCostPerToken: 6.25e-6,
            cacheReadInputCostPerToken: 5e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-opus-4-5": ClaudePricing(
            inputCostPerToken: 5e-6,
            outputCostPerToken: 2.5e-5,
            cacheCreationInputCostPerToken: 6.25e-6,
            cacheReadInputCostPerToken: 5e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-opus-4-6-20260205": ClaudePricing(
            inputCostPerToken: 5e-6,
            outputCostPerToken: 2.5e-5,
            cacheCreationInputCostPerToken: 6.25e-6,
            cacheReadInputCostPerToken: 5e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-opus-4-6": ClaudePricing(
            inputCostPerToken: 5e-6,
            outputCostPerToken: 2.5e-5,
            cacheCreationInputCostPerToken: 6.25e-6,
            cacheReadInputCostPerToken: 5e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-opus-4-7": ClaudePricing(
            inputCostPerToken: 5e-6,
            outputCostPerToken: 2.5e-5,
            cacheCreationInputCostPerToken: 6.25e-6,
            cacheReadInputCostPerToken: 5e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-opus-4-8": ClaudePricing(
            inputCostPerToken: 5e-6,
            outputCostPerToken: 2.5e-5,
            cacheCreationInputCostPerToken: 6.25e-6,
            cacheReadInputCostPerToken: 5e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-sonnet-4-5": ClaudePricing(
            inputCostPerToken: 3e-6,
            outputCostPerToken: 1.5e-5,
            cacheCreationInputCostPerToken: 3.75e-6,
            cacheReadInputCostPerToken: 3e-7,
            thresholdTokens: 200_000,
            inputCostPerTokenAboveThreshold: 6e-6,
            outputCostPerTokenAboveThreshold: 2.25e-5,
            cacheCreationInputCostPerTokenAboveThreshold: 7.5e-6,
            cacheReadInputCostPerTokenAboveThreshold: 6e-7),
        "claude-sonnet-4-6": ClaudePricing(
            inputCostPerToken: 3e-6,
            outputCostPerToken: 1.5e-5,
            cacheCreationInputCostPerToken: 3.75e-6,
            cacheReadInputCostPerToken: 3e-7,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-sonnet-4-5-20250929": ClaudePricing(
            inputCostPerToken: 3e-6,
            outputCostPerToken: 1.5e-5,
            cacheCreationInputCostPerToken: 3.75e-6,
            cacheReadInputCostPerToken: 3e-7,
            thresholdTokens: 200_000,
            inputCostPerTokenAboveThreshold: 6e-6,
            outputCostPerTokenAboveThreshold: 2.25e-5,
            cacheCreationInputCostPerTokenAboveThreshold: 7.5e-6,
            cacheReadInputCostPerTokenAboveThreshold: 6e-7),
        "claude-opus-4-20250514": ClaudePricing(
            inputCostPerToken: 1.5e-5,
            outputCostPerToken: 7.5e-5,
            cacheCreationInputCostPerToken: 1.875e-5,
            cacheReadInputCostPerToken: 1.5e-6,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-opus-4-1": ClaudePricing(
            inputCostPerToken: 1.5e-5,
            outputCostPerToken: 7.5e-5,
            cacheCreationInputCostPerToken: 1.875e-5,
            cacheReadInputCostPerToken: 1.5e-6,
            thresholdTokens: nil,
            inputCostPerTokenAboveThreshold: nil,
            outputCostPerTokenAboveThreshold: nil,
            cacheCreationInputCostPerTokenAboveThreshold: nil,
            cacheReadInputCostPerTokenAboveThreshold: nil),
        "claude-sonnet-4-20250514": ClaudePricing(
            inputCostPerToken: 3e-6,
            outputCostPerToken: 1.5e-5,
            cacheCreationInputCostPerToken: 3.75e-6,
            cacheReadInputCostPerToken: 3e-7,
            thresholdTokens: 200_000,
            inputCostPerTokenAboveThreshold: 6e-6,
            outputCostPerTokenAboveThreshold: 2.25e-5,
            cacheCreationInputCostPerTokenAboveThreshold: 7.5e-6,
            cacheReadInputCostPerTokenAboveThreshold: 6e-7),
    ]

    // GPT-5.6 Terra and Luna rates effective before 2026-07-30 (Unix 1785369600).
    // Terra/Luna values from the OpenAI pricing page snapshot in PR #2521.
    // Co-authored-by: iam-brain (historical rate values).
    static let codexGPT56PricingCutoff = Date(timeIntervalSince1970: 1_785_369_600)
    // Sol repricing is dated August 21 in https://developers.openai.com/api/docs/changelog.
    private static let codexSolPricingCutoff = Date(timeIntervalSince1970: 1_787_270_400)
    private static let codexHistoricalPricing: [String: (cutoff: Date, pricing: CodexPricing)] = [
        "gpt-5.6-sol": (Self.codexSolPricingCutoff, Self.longContextPricing(
            input: 5e-6, cached: 5e-7, write: 6.25e-6, output: (3e-5, 4.5e-5))),
        "gpt-5.6-terra": (Self.codexGPT56PricingCutoff, Self.longContextPricing(
            input: 2.5e-6, cached: 2.5e-7, write: 3.125e-6, output: (1.5e-5, 2.25e-5))),
        "gpt-5.6-luna": (Self.codexGPT56PricingCutoff, Self.longContextPricing(
            input: 1e-6, cached: 1e-7, write: 1.25e-6, output: (6e-6, 9e-6))),
    ]

    private static let claudeFullContextStandardPricingCutoff = Date(timeIntervalSince1970: 1_773_360_000)
    private static let claudeHistoricalLongContext: [String: ClaudePricing] = [
        "claude-opus-4-6": ClaudePricing(
            inputCostPerToken: 5e-6,
            outputCostPerToken: 2.5e-5,
            cacheCreationInputCostPerToken: 6.25e-6,
            cacheReadInputCostPerToken: 5e-7,
            thresholdTokens: 200_000,
            inputCostPerTokenAboveThreshold: 1e-5,
            outputCostPerTokenAboveThreshold: 3.75e-5,
            cacheCreationInputCostPerTokenAboveThreshold: 1.25e-5,
            cacheReadInputCostPerTokenAboveThreshold: 1e-6),
        "claude-sonnet-4-6": ClaudePricing(
            inputCostPerToken: 3e-6,
            outputCostPerToken: 1.5e-5,
            cacheCreationInputCostPerToken: 3.75e-6,
            cacheReadInputCostPerToken: 3e-7,
            thresholdTokens: 200_000,
            inputCostPerTokenAboveThreshold: 6e-6,
            outputCostPerTokenAboveThreshold: 2.25e-5,
            cacheCreationInputCostPerTokenAboveThreshold: 7.5e-6,
            cacheReadInputCostPerTokenAboveThreshold: 6e-7),
    ]

    static let codexModelsDevProviderID = "openai"
    /// Provider IDs emitted by Codex-compatible clients that have matching entries in models.dev.
    ///
    /// The route prefix is part of the model identity for local usage estimates. Keep both the
    /// client-facing aliases and their models.dev provider IDs here so pricing-cache fingerprints
    /// invalidate when any supported route's rates change.
    static let codexModelsDevProviderIDs: Set<String> = [
        "deepseek",
        "kimi-coding",
        "kimi-for-coding",
        "openai",
        "opencode",
        "opencode-free",
        "opencode-go",
    ]
    private static let claudeModelsDevProviderID = "anthropic"

    /// Manual version constant for the parser logic (`parseCodexFile` /
    /// `parseClaudeFile` / `normalizeXxxModel`). Bump this when the parser
    /// semantics change (e.g., model normalization rules, fallback ladder,
    /// delta handling, line-size caps) — `pricingFingerprint` rolls
    /// automatically on pricing-table edits, but parser-only changes
    /// need this nudge so caches written by the old parser version are
    /// invalidated.
    ///
    /// `Scripts/lint.sh audit-parser-version` enforces a bump whenever
    /// `CostUsageScanner.swift`, `CostUsageScanner+Claude.swift`, or
    /// `CostUsageJsonl.swift` change vs origin/mobile-dev.
    ///
    /// History:
    /// - `22` (0.76.0.1): merged upstream v0.75.0-v0.76.0 Codex scanner changes:
    ///   ChatGPT-created Auto-review requests priced at $0 from 2026-10-06 via the
    ///   session creator account (parser revision 13), identified request observers,
    ///   and project-report completeness. The fork adopts revision 13 in place by
    ///   re-reading each rollout's leaf session_meta, so the published 0.74.1.1 store
    ///   keeps every row and token snapshot instead of being reparsed or rebuilt.
    /// - `18` (0.70.0.1): upstream sparse priority-day reconciliation, aliased model
    ///   pricing and Claude compact cache adoption; invalidate fork report fingerprints.
    /// - `14` (0.56.0.1): merged upstream v0.54.1-v0.56.0 Codex scanner semantics,
    ///   including maximum cache-token selection, stale-regression handling,
    ///   omitted reasoning fields, bare usage aliases, and timestamp fallbacks.
    /// - `13` (0.54.0.1): merged upstream v0.53.0-v0.54.0 provenance, custom and
    ///   historical pricing, OpenCodex routing, and scanner/cache changes.
    /// - `12` (0.52.0.1): merged upstream v0.49.3-v0.52.0 parser, project/session
    ///   attribution, provider-qualified pricing, retention, and reconciliation changes.
    /// - `11` (0.49.2.1): merged upstream v0.48.0-v0.49.2 scanner and
    ///   pricing changes, including SQLite working-set migration, API Fast
    ///   token-class attribution, and Claude/Codex parser updates.
    /// - `10` (0.47.0.1): merged upstream v0.46.0-v0.47.0 scanner and
    ///   cache changes, including locally confirmed compact-subagent
    ///   boundaries and the corresponding persisted artifact revisions.
    /// - `9` (0.45.2.1): merged upstream v0.42.0-v0.45.2 scanner and
    ///   cache changes, including incomplete JSONL tail retention, OMP/Pi
    ///   attribution, copied-prefix and Ultra-lineage containment, explicit
    ///   unattributed-model handling, and pricing-key cache invalidation.
    /// - `7` (0.39.0.1): merged upstream v0.38.0+v0.39.0 Codex scanner
    ///   project-metadata attribution and cost formula changes. Roll the
    ///   pricing fingerprint so existing caches re-scan with the latest
    ///   session/project identity behavior.
    /// - `6` (0.36.1.1): merged upstream v0.36.0+v0.36.1 cost scanner
    ///   changes. Roll the pricing fingerprint so on-disk usage caches
    ///   re-scan with the latest parser behavior.
    /// - `5` (0.32.4.1): merged upstream v0.32.0→v0.32.4 Codex cost-scanner
    ///   rewrite (new `CostUsageScanner+CodexFastJSON.swift`, reworked truncated-prefix
    ///   handling, scan-perf changes). The regenerated parser hash rolls the Codex
    ///   producerKey axis; this parserLogicVersion bump rolls the pricingFingerprint so
    ///   the Claude axis (no producerKey) also invalidates caches written by the v0.31
    ///   parser and re-scans with the merged scanner.
    /// - `4` (0.31.0.2): merged upstream v0.29.1→v0.31.0 cost-scanner
    ///   changes — Codex `CostUsageScanner` rewrite (Spark model lane #1195,
    ///   reworked token attribution) and `CostUsageScanner+Claude` now threads
    ///   the models.dev catalog into Claude cost pricing. Upstream rolled its
    ///   producerKey hash for the Codex axis (so Codex caches invalidate on
    ///   the hash value change), but the fork's pricingFingerprint — the only
    ///   invalidation axis for Claude, which has no producerKey — did not move.
    ///   This bump rolls the fingerprint so Claude caches written by the v0.29
    ///   parser are invalidated and re-scanned with the merged parser.
    /// - `8` (0.41.0.1): upstream v0.40.0-v0.41.0 makes the persisted
    ///   Codex cost cache completeness explicit, migrates incomplete cost
    ///   maps before report generation, and expands Claude Desktop project
    ///   discovery. These changes affect attribution and cached report output.
    /// - `3` (0.29.0): merged upstream v0.28.0+v0.29.0 Codex cost-scanner
    ///   changes — standard vs fast spend/token splits in model breakdowns
    ///   (#1070) and no-recount of repeated local token snapshots when total
    ///   usage is unchanged (#1062). These change Codex token attribution, so
    ///   roll the fingerprint to invalidate caches written by the v0.27
    ///   scanner and re-scan with the merged parser.
    /// - `2` (0.23.3): parser scanner `prefixBytes` raised from 32 KB to
    ///   256 KB. Earlier 32 KB cap silently truncated every Codex CLI
    ///   0.125+ `turn_context` (~38–41 KB due to bundled AGENTS.md /
    ///   user_instructions), so `currentModel` never updated and ~93%+
    ///   of token_count events fell through to the `?? "gpt-5"` default
    ///   in `parseCodexFile`. Bumping rolls every previous version's
    ///   cache and re-scans with the fixed parser.
    /// - `1` (0.23.1): initial fingerprint contract.
    /// Version 15: v0.58 merged scanners use one catalog snapshot for amount and estimate provenance.
    /// Version 19: v0.71.0-v0.72.0 merged Codex resumed-session recovery, Claude transcript-window reuse,
    /// Pi cache-write pricing, and Grok scan scope changes.
    /// Version 20: v0.73.0 request-ledger pricing recovery and drifted-mirror pairing; published fork
    /// stores rebuild instead of adopting rows corrupted by the 0.72 request-ledger migration.
    /// Version 21: v0.74.0-v0.74.1 merged Codex turn-performance timing, cached-input coverage, and shared
    /// turn identifiers; published 0.73.0.1 stores adopt like upstream 0.73.0 stores.
    /// Version 25: v0.83.0 archived rollouts, home scoping, resumed tiers and Sol Fast pricing.
    /// Version 27: native Claude rows attest measured counters independently of tolerant cost parsing.
    /// Version 28: keep the release cache revision in step with the guarded productivity scanner fingerprint.
    /// Version 29: v0.87.0 Codex and Claude scan, pricing, and day-attribution changes.
    /// Version 30: restore v0.87's deferral of unreadable stale-revision Codex files lost in the fork merge.
    /// Version 31: v0.88.0-v0.88.1 Codex scan order, missing-parent coverage, Claude and Pi scan changes.
    /// Version 32: v0.88.2-v0.88.3 packed histories, compressed Codex sessions and per-session reports.
    static let parserLogicVersion = 32

    /// Stable string fingerprint of the pricing tables + parser logic.
    /// `CostUsageCacheIO.load` compares this against the value stored
    /// inside the cache file; on mismatch it returns an empty cache and
    /// forces a full re-scan.
    ///
    /// **Why this exists:** Mac 0.20.3 → 0.23 added `gpt-5.5` to the
    /// pricing table, but `codex-v4.json` cache from 0.20.3 era kept
    /// stale per-(day, model) token attributions — tokens stored under
    /// `gpt-5` (the old fallback default) silently survived the upgrade
    /// and showed up at gpt-5 prices instead of gpt-5.5 prices. Bumping
    /// the artifact version manually closes this round; the fingerprint
    /// closes it for **every future round** without humans needing to
    /// remember.
    static var pricingFingerprint: String {
        /// Sorted (key, encoded-prices) pairs are deterministic across
        /// runs and machines. Identical pricing tables always yield the
        /// same fingerprint; ANY edit — adding a model, removing one,
        /// OR repricing an existing model — rolls the string and
        /// invalidates every user's cache on next launch.
        ///
        /// 0.23.3 P1-2 fix: previously the fingerprint included only
        /// model NAMES, so a same-name reprice (e.g., dropping gpt-5
        /// input from $1.25/M to $1.0/M) didn't roll. That left stale
        /// baked-in `costNanos` in PiSessionCostCache (which stores
        /// costs at parse time, not on read) for repricing-only updates.
        ///
        /// Each Double is rendered with %.12g so 1.25e-6 stringifies
        /// identically across runs — Swift's default String(Double)
        /// format is already deterministic, but pinning explicit
        /// formatting makes it robust to future libc / locale changes.
        func d(_ value: Double) -> String {
            String(format: "%.12g", value)
        }
        func dOpt(_ value: Double?) -> String {
            value.map(d) ?? "_"
        }
        func iOpt(_ value: Int?) -> String {
            value.map(String.init) ?? "_"
        }

        let codexEntries = self.codex.keys.sorted().map { key in
            let p = self.codex[key]!
            return "\(key):\(d(p.inputCostPerToken)):\(d(p.outputCostPerToken)):\(dOpt(p.cacheReadInputCostPerToken))"
        }.joined(separator: ",")

        let claudeEntries = self.claude.keys.sorted().map { key in
            let p = self.claude[key]!
            return [
                key,
                d(p.inputCostPerToken),
                d(p.outputCostPerToken),
                d(p.cacheCreationInputCostPerToken),
                d(p.cacheReadInputCostPerToken),
                iOpt(p.thresholdTokens),
                dOpt(p.inputCostPerTokenAboveThreshold),
                dOpt(p.outputCostPerTokenAboveThreshold),
                dOpt(p.cacheCreationInputCostPerTokenAboveThreshold),
                dOpt(p.cacheReadInputCostPerTokenAboveThreshold),
            ].joined(separator: ":")
        }.joined(separator: ",")

        return "v\(Self.parserLogicVersion)|codex=\(codexEntries)|claude=\(claudeEntries)"
    }

    /// Returns the provider/model identities that may price a Codex model. Keep this mapping
    /// shared by direct lookup and unknown-price refresh so a newly downloaded catalog is checked
    /// under the same identity that was used to resolve the model.
    static func codexModelsDevPricingTargets(for rawModel: String) -> [(providerID: String, modelID: String)] {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let slash = trimmed.firstIndex(of: "/") {
            let routeID = String(trimmed[..<slash]).lowercased()
            let modelID = String(trimmed[trimmed.index(after: slash)...])
            guard !routeID.isEmpty, !modelID.isEmpty,
                  self.codexModelsDevProviderIDs.contains(routeID)
            else { return [] }

            var targets = ModelsDevPricingTargetResolver.targets(providerID: routeID, modelID: trimmed)
                .map { ($0.providerID, $0.modelID) }
            if routeID == self.codexModelsDevProviderID {
                let normalized = self.normalizeCodexModel(modelID)
                if normalized != modelID {
                    targets.append((self.codexModelsDevProviderID, normalized))
                }
            }
            return targets
        }

        let normalized = self.normalizeCodexModel(trimmed)
        var targets = [(self.codexModelsDevProviderID, trimmed)]
        if normalized != trimmed {
            targets.append((self.codexModelsDevProviderID, normalized))
        }
        return targets
    }

    static func normalizeCodexModel(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("openai/") {
            trimmed = String(trimmed.dropFirst("openai/".count))
        }

        // OpenAI routes the unsuffixed gpt-5.6 alias to Sol.
        if trimmed == "gpt-5.6" {
            return "gpt-5.6-sol"
        }

        // Codex uses gpt-reserve for the Luna Reserve quota bucket.
        if trimmed == "gpt-reserve" {
            return "gpt-5.6-luna"
        }

        // OpenAI's Daybreak aliases currently point to Sol (blue) and Cyber (red).
        // https://developers.openai.com/api/docs/pricing
        if trimmed == "gpt-daybreak-blue-latest" {
            return "gpt-5.6-sol"
        }
        if trimmed == "gpt-daybreak-red-latest" {
            return "gpt-5.6-cyber"
        }

        if self.codex[trimmed] != nil {
            return trimmed
        }

        if let datedSuffix = trimmed.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) {
            let base = String(trimmed[..<datedSuffix.lowerBound])
            if self.codex[base] != nil {
                return base
            }
        }
        return trimmed
    }

    static func isCodexUnattributedModel(_ raw: String) -> Bool {
        self.normalizeCodexModel(raw) == self.codexUnattributedModel
    }

    static func codexDisplayLabel(model: String) -> String? {
        let key = self.normalizeCodexModel(model)
        return self.codex[key]?.displayLabel
    }

    static func normalizeClaudeModel(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("anthropic.") {
            trimmed = String(trimmed.dropFirst("anthropic.".count))
        }

        if let lastDot = trimmed.lastIndex(of: "."),
           trimmed.contains("claude-")
        {
            let tail = String(trimmed[trimmed.index(after: lastDot)...])
            if tail.hasPrefix("claude-") {
                trimmed = tail
            }
        }

        if let vRange = trimmed.range(of: #"-v\d+:\d+$"#, options: .regularExpression) {
            trimmed.removeSubrange(vRange)
        }

        if let baseRange = trimmed.range(of: #"-\d{8}$"#, options: .regularExpression) {
            let base = String(trimmed[..<baseRange.lowerBound])
            if self.claude[base] != nil {
                return base
            }
        }

        return trimmed
    }

    static func customPricingOverlay(fileURL: URL? = nil) -> CostUsageCustomPricing {
        CostUsageCustomPricing.load(fileURL: fileURL)
    }

    static func resolvedCodexPricing(
        model: String,
        pricingDate: Date? = nil,
        modelsDevCatalog: ModelsDevCatalog?,
        modelsDevCacheRoot: URL?,
        pricingResolver: CodexResolver? = nil) -> CodexPricing?
    {
        let key = pricingResolver?.normalize(model) ?? self.normalizeCodexModel(model)
        guard key != self.codexUnattributedModel else { return nil }
        // Known historical rates take precedence over today’s catalog. Callers resolve custom
        // overlays before reaching this lookup.
        if let pricingDate,
           let historical = self.codexHistoricalPricing[key],
           pricingDate < historical.cutoff
        {
            return historical.pricing
        }
        return if let pricingResolver {
            pricingResolver.currentPricing(model)
        } else {
            self.currentCodexPricing(model: model, key: key, catalog: modelsDevCatalog, cacheRoot: modelsDevCacheRoot)
        }
    }

    static func currentCodexPricing(
        model: String,
        key: String,
        catalog: ModelsDevCatalog?,
        cacheRoot: URL?) -> CodexPricing?
    {
        if let lookup = self.codexModelsDevLookup(model: model, catalog: catalog, cacheRoot: cacheRoot) {
            let bundled = lookup.pricing.providerID == self.codexModelsDevProviderID ? self.codex[key] : nil
            // A missing catalog context block means models.dev has no long-context opinion, so use
            // the bundled tuple. Once the block exists, preserve its omissions and normal fallback
            // semantics instead of filling individual fields from a different pricing source.
            let bundledLongContext = lookup.pricing.thresholdTokens == nil ? bundled : nil
            let cacheReadAboveThreshold = lookup.pricing.cacheReadInputCostPerTokenAboveThreshold
                ?? (lookup.pricing.thresholdTokens != nil
                    ? lookup.pricing.cacheReadInputCostPerToken
                    ?? lookup.pricing.inputCostPerTokenAboveThreshold
                    ?? lookup.pricing.inputCostPerToken
                    : bundledLongContext?.cacheReadInputCostPerTokenAboveThreshold)
            let cacheWriteAboveThreshold = lookup.pricing.cacheCreationInputCostPerTokenAboveThreshold
                ?? (lookup.pricing.thresholdTokens != nil
                    ? lookup.pricing.cacheCreationInputCostPerToken
                    ?? lookup.pricing.inputCostPerTokenAboveThreshold
                    ?? lookup.pricing.inputCostPerToken
                    : bundledLongContext?.cacheWriteInputCostPerTokenAboveThreshold)
            return CodexPricing(
                inputCostPerToken: lookup.pricing.inputCostPerToken,
                outputCostPerToken: lookup.pricing.outputCostPerToken,
                cacheReadInputCostPerToken: lookup.pricing.cacheReadInputCostPerToken
                    ?? bundled?.cacheReadInputCostPerToken,
                cacheWriteInputCostPerToken: lookup.pricing.cacheCreationInputCostPerToken
                    ?? bundled?.cacheWriteInputCostPerToken,
                thresholdTokens: lookup.pricing.thresholdTokens ?? bundled?.thresholdTokens,
                inputCostPerTokenAboveThreshold: lookup.pricing.inputCostPerTokenAboveThreshold
                    ?? bundledLongContext?.inputCostPerTokenAboveThreshold,
                outputCostPerTokenAboveThreshold: lookup.pricing.outputCostPerTokenAboveThreshold
                    ?? bundledLongContext?.outputCostPerTokenAboveThreshold,
                cacheReadInputCostPerTokenAboveThreshold: cacheReadAboveThreshold,
                cacheWriteInputCostPerTokenAboveThreshold: cacheWriteAboveThreshold)
        }

        if let pricing = self.codex[key] {
            return pricing
        }

        // Preserve the fork's family fallback for unqualified OpenAI models while keeping
        // upstream's provider-qualified pricing isolation. A routed DeepSeek/Kimi/OpenCode
        // model must never fall through to an OpenAI family rate.
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = trimmed.firstIndex(of: "/") {
            let routeID = String(trimmed[..<slash]).lowercased()
            guard routeID == self.codexModelsDevProviderID else { return nil }
        }
        return self.resolveCodexPricing(model: model)
    }

    /// Resolves the provider-qualified model IDs written by Codex-compatible clients without
    /// falling back to OpenAI pricing for an unrelated route. Unqualified model IDs retain the
    /// historical OpenAI behavior, including the gpt-5.6 alias lookup.
    static func codexModelsDevLookup(
        model rawModel: String,
        catalog: ModelsDevCatalog?,
        cacheRoot: URL?) -> ModelsDevPricingLookup?
    {
        #if DEBUG
        self.codexPricingWorkRecorder?.recordCatalogLookup()
        #endif
        for target in self.codexModelsDevPricingTargets(for: rawModel) {
            if let lookup = self.modelsDevLookup(
                providerID: target.providerID,
                model: target.modelID,
                catalog: catalog,
                cacheRoot: cacheRoot)
            {
                return lookup
            }
        }
        return nil
    }

    static func codexPriorityCostUSD(
        model: String,
        inputTokens: Int,
        cachedInputTokens: Int = 0,
        cacheWriteInputTokens: Int = 0,
        outputTokens: Int,
        pricingDate: Date? = nil,
        modelsDevCatalog: ModelsDevCatalog? = nil,
        modelsDevCacheRoot: URL? = nil,
        customPricing: CostUsageCustomPricing? = nil,
        pricingResolver: CodexResolver? = nil) -> Double?
    {
        guard let multiplier = self.codexPriorityMultiplier(model: model, inputTokens: inputTokens) else { return nil }
        return self.codexCostUSD(
            model: model,
            inputTokens: inputTokens,
            cachedInputTokens: cachedInputTokens,
            outputTokens: outputTokens,
            cacheWriteInputTokens: cacheWriteInputTokens,
            pricingDate: pricingDate,
            modelsDevCatalog: modelsDevCatalog,
            modelsDevCacheRoot: modelsDevCacheRoot,
            customPricing: customPricing,
            pricingResolver: pricingResolver)
            .map { $0 * multiplier }
    }

    static func codexPriorityMultiplier(model: String, inputTokens: Int) -> Double? {
        // Keep the established cutoff for models without published long-context Fast rates.
        guard inputTokens <= self.codexPriorityInputTokenLimit || self.codexAPIFastAllowsLongContext(model: model)
        else { return nil }
        return self.codexAPIFastMultiplier(model: model)
    }

    /// Current public API Fast rates normalized against Standard API pricing. These are deliberately
    /// distinct from ChatGPT/Codex Fast credit multipliers, which do not represent a USD charge.
    static func codexAPIFastMultiplier(model: String) -> Double? {
        switch self.normalizeCodexModel(model) {
        case "gpt-5.4", "gpt-5.4-mini", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna": 2
        case "gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-6.2-astra", "gpt-6.2-sol",
             "gpt-6.3-astra": 2
        case "gpt-5.5": 2.5
        default: nil
        }
    }

    /// Published API rates, including the promotion ending at midnight Pacific on March 1, 2027.
    static func codexAPIUltrafastMultiplier(model: String, date: Date?) -> Double? {
        switch self.normalizeCodexModel(model) {
        case "gpt-6-astra", "gpt-6.1-sol": 6
        case "gpt-6.2-astra", "gpt-6.2-sol":
            date.map { $0.timeIntervalSince1970 < 1_803_888_000 ? 3 : 6 }
        default: nil
        }
    }

    private static func codexAPIFastAllowsLongContext(model: String) -> Bool {
        switch self.normalizeCodexModel(model) {
        case "gpt-6-astra", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-6.2-astra", "gpt-6.2-sol",
             "gpt-6.3-astra": true
        default: false
        }
    }

    static func codexCostUSD(
        pricing: CodexPricing,
        inputTokens: Int,
        cachedInputTokens: Int,
        cacheWriteInputTokens: Int = 0,
        outputTokens: Int) -> Double
    {
        // Codex/OpenAI reports `input_tokens` as the total prompt size, with cached reads as a
        // SUBSET of it. Cache writes (when tracked separately, e.g. Pi) are also a subset of the
        // non-cached remainder. Clamp so tokens are never invented or double-billed.
        let totalInput = max(0, inputTokens)
        let cached = min(max(0, cachedInputTokens), totalInput)
        let remainingAfterCache = totalInput - cached
        let cacheWrite = min(max(0, cacheWriteInputTokens), remainingAfterCache)
        let nonCached = remainingAfterCache - cacheWrite
        let cachedRate = pricing.cacheReadInputCostPerToken ?? pricing.inputCostPerToken

        let usesLongContextRates = pricing.thresholdTokens.map { totalInput > $0 } ?? false
        let inputRate = usesLongContextRates
            ? pricing.inputCostPerTokenAboveThreshold ?? pricing.inputCostPerToken
            : pricing.inputCostPerToken
        let cachedInputRate = usesLongContextRates
            ? pricing.cacheReadInputCostPerTokenAboveThreshold ?? pricing.cacheReadInputCostPerToken ?? inputRate
            : cachedRate
        let cacheWriteRate = usesLongContextRates
            ? pricing.cacheWriteInputCostPerTokenAboveThreshold
            ?? pricing.cacheWriteInputCostPerToken
            ?? inputRate
            : pricing.cacheWriteInputCostPerToken ?? inputRate
        let outputRate = usesLongContextRates
            ? pricing.outputCostPerTokenAboveThreshold ?? pricing.outputCostPerToken
            : pricing.outputCostPerToken

        return (Double(nonCached) * inputRate)
            + (Double(cached) * cachedInputRate)
            + (Double(cacheWrite) * cacheWriteRate)
            + (Double(max(0, outputTokens)) * outputRate)
    }

    static func isCodexModelKnown(_ raw: String) -> Bool {
        let key = self.normalizeCodexModel(raw)
        return self.codex[key] != nil
    }

    /// Provider-specific by design: Codex exactness uses its own bundled table and models.dev routes.
    /// Family fallbacks remain estimates for unqualified models.
    /// Provider-qualified routes are exact only in their own models.dev provider.
    static func hasExactCodexPricing(
        _ raw: String,
        modelsDevCatalog: ModelsDevCatalog?,
        pricingResolver: CodexResolver? = nil) -> Bool
    {
        if let pricingResolver { return pricingResolver.hasExactPricing(raw) }
        let key = self.normalizeCodexModel(raw)
        guard key != self.codexUnattributedModel else { return false }
        let immutableCatalog = modelsDevCatalog ?? ModelsDevCatalog(providers: [:])
        if self.codexModelsDevLookup(model: raw, catalog: immutableCatalog, cacheRoot: nil) != nil {
            return true
        }
        return self.codex[key] != nil
    }

    private static func resolveCodexPricing(model: String) -> CodexPricing? {
        let key = self.normalizeCodexModel(model)
        if let exact = self.codex[key] { return exact }
        let resolver = CodexFamilyResolver()
        guard let parsed = resolver.parse(key),
              let fallback = resolver.findFallback(for: parsed, in: self.codex)
        else { return nil }
        let strategy = fallback.strategy.rawValue
        let fallbackKey = fallback.key
        Task { @Sendable in
            await UnknownModelDiagnostics.shared.record(
                providerKey: "codex",
                rawModel: key,
                fallbackKey: fallbackKey,
                strategyName: strategy)
        }
        return fallback.pricing
    }

    static func claudeCostUSD(
        model: String,
        inputTokens: Int,
        cacheReadInputTokens: Int,
        cacheCreationInputTokens: Int,
        cacheCreationInputTokens1h: Int = 0,
        outputTokens: Int,
        pricingDate: Date? = nil,
        modelsDevCatalog: ModelsDevCatalog? = nil,
        modelsDevCacheRoot: URL? = nil) -> Double?
    {
        let tokens = ClaudeCostTokens(
            input: inputTokens,
            cacheRead: cacheReadInputTokens,
            cacheCreation: cacheCreationInputTokens,
            cacheCreation1h: cacheCreationInputTokens1h,
            output: outputTokens)
        let key = self.normalizeClaudeModel(model)
        return self.claudeCostUSD(model: model, normalizedModel: key, tokens: tokens, pricingDate: pricingDate) {
            self.claudeModelsDevLookup(model: model, catalog: modelsDevCatalog, cacheRoot: modelsDevCacheRoot)
                .map { self.claudeListPrice($0.pricing) }
        }
    }

    private static func claudeCostUSD(
        model: String,
        normalizedModel key: String,
        tokens: ClaudeCostTokens,
        pricingDate: Date?,
        listPrice: () -> ClaudeListPrice?) -> Double?
    {
        if let pricingDate,
           let historicalPricing = self.claudeHistoricalLongContext[key],
           let currentPricing = self.claude[key]
        {
            return self.claudeCostUSD(
                pricing: pricingDate < self.claudeFullContextStandardPricingCutoff
                    ? historicalPricing
                    : currentPricing,
                tokens: tokens)
        }
        if let price = listPrice() { return self.claudeCostUSD(pricing: price.pricing, tokens: tokens) }

        if let pricing = self.claude[key] {
            return self.claudeCostUSD(pricing: pricing, tokens: tokens)
        }

        guard let pricing = self.resolveClaudePricing(model: model) else { return nil }
        return self.claudeCostUSD(pricing: pricing, tokens: tokens)
    }

    private static func claudeCostUSD(
        pricing: ClaudePricing,
        tokens: ClaudeCostTokens) -> Double
    {
        let input = max(0, tokens.input)
        let cacheRead = max(0, tokens.cacheRead)
        let cacheCreationTotal = max(0, tokens.cacheCreation)
        let cacheCreation1h = min(max(0, tokens.cacheCreation1h), cacheCreationTotal)
        let cacheCreation5m = cacheCreationTotal - cacheCreation1h
        let usesLongContextRates = pricing.thresholdTokens.map { threshold in
            // Nonnegative components that overflow necessarily exceed every representable threshold.
            CheckedSum.integers([input, cacheRead, cacheCreationTotal]).map { $0 > threshold } ?? true
        } ?? false
        let inputRate = usesLongContextRates
            ? pricing.inputCostPerTokenAboveThreshold ?? pricing.inputCostPerToken
            : pricing.inputCostPerToken
        let cacheReadRate = usesLongContextRates
            ? pricing.cacheReadInputCostPerTokenAboveThreshold ?? pricing.cacheReadInputCostPerToken
            : pricing.cacheReadInputCostPerToken
        let cacheCreation5mRate = usesLongContextRates
            ? pricing.cacheCreationInputCostPerTokenAboveThreshold ?? pricing.cacheCreationInputCostPerToken
            : pricing.cacheCreationInputCostPerToken
        let outputRate = usesLongContextRates
            ? pricing.outputCostPerTokenAboveThreshold ?? pricing.outputCostPerToken
            : pricing.outputCostPerToken

        return Double(input) * inputRate
            + Double(cacheRead) * cacheReadRate
            + Double(cacheCreation5m) * cacheCreation5mRate
            + Double(cacheCreation1h) * inputRate * 2
            + Double(max(0, tokens.output)) * outputRate
    }

    static func claudeCostUSD(pricing: ModelsDevPricingInfo, tokens: ClaudeCostTokens) -> Double {
        self.claudeCostUSD(pricing: self.claudeListPrice(pricing).pricing, tokens: tokens)
    }

    static func isClaudeModelKnown(_ raw: String) -> Bool {
        let key = self.normalizeClaudeModel(raw)
        return self.claude[key] != nil
    }

    /// Provider-specific by design: Claude exactness uses its own bundled table and models.dev catalog.
    /// Family fallbacks remain estimates even if a newer cache later appears.
    static func hasExactClaudePricing(
        _ raw: String,
        modelsDevCatalog: ModelsDevCatalog?) -> Bool
    {
        let key = self.normalizeClaudeModel(raw)
        let immutableCatalog = modelsDevCatalog ?? ModelsDevCatalog(providers: [:])
        if self.modelsDevLookup(
            providerID: self.claudeModelsDevProviderID,
            model: raw,
            catalog: immutableCatalog,
            cacheRoot: nil) != nil
        {
            return true
        }
        return self.claude[key] != nil
    }

    private static func resolveClaudePricing(model: String) -> ClaudePricing? {
        let key = self.normalizeClaudeModel(model)
        if let exact = self.claude[key] { return exact }
        let resolver = ClaudeFamilyResolver()
        guard let parsed = resolver.parse(key),
              let fallback = resolver.findFallback(for: parsed, in: self.claude)
        else { return nil }
        let strategy = fallback.strategy.rawValue
        let fallbackKey = fallback.key
        Task { @Sendable in
            await UnknownModelDiagnostics.shared.record(
                providerKey: "claude",
                rawModel: key,
                fallbackKey: fallbackKey,
                strategyName: strategy)
        }
        return fallback.pricing
    }

    static func modelsDevCatalog(now: Date = Date(), cacheRoot: URL? = nil) -> ModelsDevCatalog? {
        ModelsDevCache.load(now: now, cacheRoot: cacheRoot).artifact?.catalog
    }

    private static func modelsDevLookup(
        providerID: String,
        model: String,
        catalog: ModelsDevCatalog?,
        cacheRoot: URL?) -> ModelsDevPricingLookup?
    {
        if let catalog {
            return catalog.pricing(providerID: providerID, modelID: model)
        }

        return ModelsDevPricingPipeline.lookup(
            providerID: providerID,
            modelID: model,
            cacheRoot: cacheRoot)
    }
}

extension CostUsagePricing {
    /// A catalog price as plain numbers. Reports need it for every message, and a catalog entry holds five strings.
    struct ClaudeListPrice {
        let pricing: ClaudePricing
        let hasCacheReadRate: Bool
        let hasCacheWriteRate: Bool
        let hasOneHourWriteRate: Bool
    }

    static func claudeListPrice(_ listed: ModelsDevPricingInfo) -> ClaudeListPrice {
        // Provider-specific by design: OpenAI's threshold also applies to usage recorded by Claude Code.
        let bundledThreshold = listed.providerID == self.codexModelsDevProviderID
            ? self.codex[self.normalizeCodexModel(listed.modelID)]?.thresholdTokens
            : nil
        return ClaudeListPrice(
            pricing: ClaudePricing(
                inputCostPerToken: listed.inputCostPerToken,
                outputCostPerToken: listed.outputCostPerToken,
                cacheCreationInputCostPerToken: listed.cacheCreationInputCostPerToken ?? listed.inputCostPerToken,
                cacheReadInputCostPerToken: listed.cacheReadInputCostPerToken ?? listed.inputCostPerToken,
                thresholdTokens: bundledThreshold ?? listed.thresholdTokens,
                inputCostPerTokenAboveThreshold: listed.inputCostPerTokenAboveThreshold,
                outputCostPerTokenAboveThreshold: listed.outputCostPerTokenAboveThreshold,
                cacheCreationInputCostPerTokenAboveThreshold: listed.cacheCreationInputCostPerTokenAboveThreshold,
                cacheReadInputCostPerTokenAboveThreshold: listed.cacheReadInputCostPerTokenAboveThreshold),
            hasCacheReadRate: listed.cacheReadInputCostPerToken != nil,
            hasCacheWriteRate: listed.cacheCreationInputCostPerToken != nil,
            hasOneHourWriteRate: listed.providerID == self.claudeModelsDevProviderID)
    }

    /// One synchronous Claude scan owns the catalog snapshot and exact-input model memos.
    final class ClaudeResolver {
        private let now: Date
        private let cacheRoot: URL?
        private var catalog: ModelsDevCatalog?
        private var normalizedModels = CostUsageModelMemo<String>()
        private var listPrices = CostUsageModelMemo<ClaudeListPrice?>()

        init(now: Date, cacheRoot: URL?) {
            self.now = now
            self.cacheRoot = cacheRoot
        }

        init(catalog: ModelsDevCatalog) {
            self.now = Date(timeIntervalSince1970: 0)
            self.cacheRoot = nil
            self.catalog = catalog
        }

        @discardableResult
        func prepareCatalog() -> ModelsDevCatalog {
            if let catalog = self.catalog {
                return catalog
            }
            let catalog = CostUsagePricing.modelsDevCatalog(now: self.now, cacheRoot: self.cacheRoot)
                ?? ModelsDevCatalog(providers: [:])
            self.catalog = catalog
            return catalog
        }

        func normalize(_ model: String) -> String {
            self.normalizedModels.value(for: model) { model in
                #if DEBUG
                CostUsageScanner.recordClaudeScanWork(.normalizationCacheMiss)
                #endif
                return CostUsagePricing.normalizeClaudeModel(model)
            }
        }

        private func listPrice(_ model: String) -> ClaudeListPrice? {
            let catalog = self.prepareCatalog()
            return self.listPrices.value(for: model) { model in
                let value = CostUsagePricing.claudeModelsDevLookup(model: model, catalog: catalog, cacheRoot: nil)
                #if DEBUG
                CostUsageScanner.recordClaudeScanWork(.catalogModelLookup(found: value != nil))
                #endif
                return value.map { CostUsagePricing.claudeListPrice($0.pricing) }
            }
        }

        func hasCacheTariffs(
            model: String, read: Int, fiveMinute: Int, oneHour: Int, pricingDate: Date?) -> Bool
        {
            let key = self.normalize(model)
            // Provider-specific by design: Claude cache tariffs include its dated context and one-hour write rates.
            if pricingDate != nil, CostUsagePricing.claudeHistoricalLongContext[key] != nil,
               CostUsagePricing.claude[key] != nil { return true }
            guard let price = self.listPrice(model) else { return CostUsagePricing.claude[key] != nil }
            return (read == 0 || price.hasCacheReadRate)
                && (fiveMinute == 0 || price.hasCacheWriteRate)
                && (oneHour == 0 || price.hasOneHourWriteRate)
        }

        func costUSD(
            model: String,
            providerID: String? = nil,
            inputTokens: Int,
            cacheReadInputTokens: Int,
            cacheCreationInputTokens: Int,
            cacheCreationInputTokens1h: Int = 0,
            outputTokens: Int,
            pricingDate: Date? = nil) -> Double?
        {
            let tokens = ClaudeCostTokens(
                input: inputTokens,
                cacheRead: cacheReadInputTokens,
                cacheCreation: cacheCreationInputTokens,
                cacheCreation1h: cacheCreationInputTokens1h,
                output: outputTokens)
            // Explicit provider routes stay in this catalog snapshot and never borrow another vendor's price.
            if let providerID {
                guard let lookup = self.prepareCatalog().pricing(providerID: providerID, modelID: model)
                else { return nil }
                return CostUsagePricing.claudeCostUSD(pricing: lookup.pricing, tokens: tokens)
            }
            let key = self.normalize(model)
            return CostUsagePricing.claudeCostUSD(
                model: model,
                normalizedModel: key,
                tokens: tokens,
                pricingDate: pricingDate)
            {
                self.listPrice(model)
            }
        }
    }

    /// Bare Claude-routed IDs may match first-party models.dev vendors. Recognizable model families
    /// stay with their vendor, while unknown bare IDs must have one unambiguous catalog match.
    /// Provider-specific by design: first-party vendor routing for bare Claude model IDs.
    static let claudeFirstPartyModelsDevProviderIDs: [String] = [
        Self.claudeModelsDevProviderID,
        "openai",
        "google",
        "moonshot",
        "kimi-for-coding",
        "minimax",
        "deepseek",
    ]

    static func claudeModelsDevPricingTargets(for rawModel: String) -> [(providerID: String, modelID: String)] {
        var targets = self.claudeUnaliasedModelsDevPricingTargets(for: rawModel)
        // Claude's documented context-window alias stays inside Kimi Code, after every exact route match.
        if targets.contains(where: {
            $0.providerID == "kimi-for-coding"
                && $0.modelID.trimmingCharacters(in: .whitespacesAndNewlines) == "k3[1m]"
        }) {
            targets.append(("kimi-for-coding", "k3"))
        }
        return targets
    }

    private static func claudeUnaliasedModelsDevPricingTargets(
        for rawModel: String) -> [(providerID: String, modelID: String)]
    {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let slash = trimmed.firstIndex(of: "/") {
            let codexTargets = self.codexModelsDevPricingTargets(for: trimmed)
            if !codexTargets.isEmpty {
                return codexTargets
            }

            let routeID = String(trimmed[..<slash]).lowercased()
            let modelID = String(trimmed[trimmed.index(after: slash)...])
            guard !routeID.isEmpty, !modelID.isEmpty,
                  self.claudeFirstPartyModelsDevProviderIDs.contains(routeID)
            else { return [] }
            return self.claudeModelsDevModelIDs(for: modelID).map { (routeID, $0) }
        }

        let providerIDs = self.claudeFirstPartyModelsDevPreferredProviderIDs(for: trimmed)
            ?? self.claudeFirstPartyModelsDevProviderIDs
        let modelIDs = self.claudeModelsDevModelIDs(for: trimmed)
        return providerIDs.flatMap { providerID in
            modelIDs.map { (providerID, $0) }
        }
    }

    private static func claudeModelsDevModelIDs(for rawModel: String) -> [String] {
        let normalized = self.normalizeClaudeModel(rawModel)
        return normalized == rawModel ? [rawModel] : [rawModel, normalized]
    }

    private static func claudeFirstPartyModelsDevPreferredProviderIDs(for rawModel: String) -> [String]? {
        let model = self.normalizeClaudeModel(rawModel).lowercased()
        if model.hasPrefix("claude-") {
            return [self.claudeModelsDevProviderID]
        }
        let openAIReasoningFamily = ["o1", "o3", "o4"].contains {
            model == $0 || model.hasPrefix("\($0)-")
        }
        if openAIReasoningFamily
            || ["gpt-", "chatgpt-", "text-embedding-"].contains(where: model.hasPrefix)
        {
            // Provider-specific by design: recognizable model families stay in their owning first-party catalog.
            return ["openai"]
        }
        if ["gemini-", "gemma-", "deep-research-", "veo-", "lyria-"].contains(where: model.hasPrefix) {
            return ["google"]
        }
        if model == "kimi-for-coding" || model == "k3" || model == "k3[1m]" || model.hasPrefix("k3-") {
            return ["kimi-for-coding"]
        }
        if model.hasPrefix("kimi-") || model.hasPrefix("moonshot-") {
            return ["moonshot", "kimi-for-coding"]
        }
        if model.hasPrefix("minimax-") {
            return ["minimax"]
        }
        if model.hasPrefix("deepseek-") {
            return ["deepseek"]
        }
        return nil
    }

    fileprivate static func claudeModelsDevLookup(
        model rawModel: String,
        catalog: ModelsDevCatalog?,
        cacheRoot: URL?) -> ModelsDevPricingLookup?
    {
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicitRoute = trimmed.contains("/")
        let hasPreferredVendor = self.claudeFirstPartyModelsDevPreferredProviderIDs(for: trimmed) != nil
        var matches: [ModelsDevPricingLookup] = []
        for target in self.claudeModelsDevPricingTargets(for: rawModel) {
            if let lookup = self.modelsDevLookup(
                providerID: target.providerID,
                model: target.modelID,
                catalog: catalog,
                cacheRoot: cacheRoot)
            {
                if hasExplicitRoute || hasPreferredVendor {
                    return lookup
                }
                matches.append(lookup)
            }
        }
        let matchedProviderIDs = Set(matches.map(\.pricing.providerID))
        guard matchedProviderIDs.count == 1 else { return nil }
        return matches.first
    }
}

// swiftlint:enable type_body_length
