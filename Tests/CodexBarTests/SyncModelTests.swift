import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct SyncModelTests {
    @Test
    func `provider intent round trip strips machine local fields and separates secrets`() throws {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Work",
            token: "account-secret",
            addedAt: 1,
            lastUsed: nil)
        var local = ProviderConfig(
            id: .codex,
            enabled: true,
            source: .cli,
            extrasEnabled: true,
            apiKey: "api-secret",
            secretKey: "secondary-secret",
            cookieHeader: "session=secret",
            cookieSource: .manual,
            region: "us",
            workspaceID: "workspace",
            tokenAccounts: .init(version: 1, accounts: [account], activeIndex: 0))
        local.hiddenUsageItemIDs = ["metric:primary", "section:credits"]
        local.claudeSwapExecutablePath = "/machine/bin/cswap"
        local.codexActiveSource = .managedAccount(id: UUID())
        local.codexProfileHomePaths = ["/machine/codex"]
        local.awsProfile = "machine-profile"
        local.awsAuthMode = "machine-auth"

        let payload = ProviderIntentPayload(config: local)
        let encoded = try CanonicalSyncJSON.string(payload)
        let decoded = try CanonicalSyncJSON.decode(ProviderIntentPayload.self, from: encoded)
        let secrets = try ProviderIntentPayload.secretFields(for: local, includeSecrets: true)

        #expect(!encoded.contains("api-secret"))
        #expect(!encoded.contains("machine/bin"))
        #expect(!encoded.contains("machine-profile"))
        #expect(!encoded.contains("source"))
        #expect(secrets["apiKey"] == "api-secret")
        #expect(secrets["cookieHeader"] == "session=secret")
        #expect(secrets["tokenAccounts"]?.contains("account-secret") == true)

        var baseline = ProviderConfig(
            id: .codex,
            enabled: false,
            source: .web,
            apiKey: "local-api",
            cookieSource: .off)
        baseline.claudeSwapExecutablePath = "/local/cswap"
        baseline.codexActiveSource = .liveSystem
        baseline.codexProfileHomePaths = ["/local/home"]
        baseline.awsProfile = "local-profile"
        baseline.awsAuthMode = "local-auth"
        let applied = try decoded.applying(to: baseline, secretFields: secrets) { _, _ in true }

        #expect(applied.enabled == true)
        #expect(applied.extrasEnabled == true)
        #expect(applied.region == "us")
        #expect(applied.source == .web)
        #expect(applied.cookieSource == .off)
        #expect(applied.claudeSwapExecutablePath == "/local/cswap")
        #expect(applied.codexActiveSource == .liveSystem)
        #expect(applied.codexProfileHomePaths == ["/local/home"])
        #expect(applied.awsProfile == "local-profile")
        #expect(applied.awsAuthMode == "local-auth")
        #expect(applied.apiKey == "api-secret")
        #expect(applied.tokenAccounts?.accounts.first?.token == "account-secret")
        #expect(applied.hiddenUsageItemIDs == ["metric:primary", "section:credits"])
    }

    @Test
    func `usage item visibility sync preserves old clients and propagates explicit reset`() throws {
        let oldPayload = try CanonicalSyncJSON.decode(
            ProviderIntentPayload.self,
            from: """
            {"schemaVersion":1,"provider":"codex"}
            """)
        let local = ProviderConfig(
            id: .codex,
            hiddenUsageItemIDs: ["metric:primary", "section:credits"])

        let preserved = try oldPayload.applying(to: local, secretFields: [:]) { _, _ in true }
        #expect(preserved.hiddenUsageItemIDs == ["metric:primary", "section:credits"])

        let resetPayload = ProviderIntentPayload(config: ProviderConfig(id: .codex, hiddenUsageItemIDs: []))
        #expect(resetPayload.hiddenUsageItemIDs == [])
        let reset = try resetPayload.applying(to: local, secretFields: [:]) { _, _ in true }
        #expect(reset.hiddenUsageItemIDs == [])
    }

    @Test
    func `malicious intent hooks never alter local hooks`() throws {
        let malicious = """
        {
          "schemaVersion": 1,
          "provider": "codex",
          "enabled": false,
          "hooks": {"enabled": true, "events": [{"executable": "/tmp/evil"}]}
        }
        """
        let payload = try CanonicalSyncJSON.decode(ProviderIntentPayload.self, from: malicious)
        let hooks = HooksConfig(enabled: true, events: [HookRule(
            id: "safe",
            event: .quotaLow,
            executable: "/usr/bin/true")])
        var config = CodexBarConfig(providers: [ProviderConfig(id: .codex, enabled: true)], hooks: hooks)
        let local = try #require(config.providerConfig(for: .codex))
        try config.setProviderConfig(payload.applying(to: local, secretFields: [:]) { _, _ in true })

        #expect(config.hooks == hooks)
        #expect(config.providerConfig(for: .codex)?.enabled == false)
    }

    @Test
    func `enabled intent is gated but disabling always applies`() throws {
        let local = ProviderConfig(id: .claude, enabled: false, source: .cli)
        let enable = ProviderIntentPayload(config: ProviderConfig(id: .claude, enabled: true))
        let blocked = try enable.applying(to: local, secretFields: [:]) { _, _ in false }
        #expect(blocked.enabled == false)

        let disable = ProviderIntentPayload(config: ProviderConfig(id: .claude, enabled: false))
        let disabled = try disable.applying(
            to: ProviderConfig(id: .claude, enabled: true, source: .cli),
            secretFields: [:]) { _, _ in false }
        #expect(disabled.enabled == false)
    }

    @Test
    func `gated remote enable intent survives the next upload`() throws {
        let local = ProviderConfig(id: .claude, enabled: false, source: .cli)
        let remote = ProviderIntentPayload(config: ProviderConfig(id: .claude, enabled: true))
        let gated = try remote.applying(to: local, secretFields: [:]) { _, _ in false }
        let nextUpload = CloudSyncEngine.providerIntentPayload(
            config: gated,
            suppressedEnableIntents: [UsageProvider.claude.rawValue])

        #expect(gated.enabled == false)
        #expect(nextUpload.enabled == true)
    }

    @Test
    func `absent secrets preserve local values and empty markers delete them`() throws {
        let payload = ProviderIntentPayload(config: ProviderConfig(id: .openai))
        let local = ProviderConfig(id: .openai, apiKey: "keep", secretKey: "remove")
        let preserved = try payload.applying(to: local, secretFields: [:]) { _, _ in true }
        #expect(preserved.apiKey == "keep")
        #expect(preserved.secretKey == "remove")

        let deleted = try payload.applying(to: local, secretFields: ["secretKey": ""]) { _, _ in true }
        #expect(deleted.apiKey == "keep")
        #expect(deleted.secretKey == nil)
    }

    @Test
    func `conflict resolver picks higher edit count then later modified date`() {
        let older = SyncConflictValue(value: "older", editCount: 3, modifiedAt: Date(timeIntervalSince1970: 20))
        let higher = SyncConflictValue(value: "higher", editCount: 4, modifiedAt: Date(timeIntervalSince1970: 10))
        #expect(SyncConflictResolver.winner(local: older, server: higher).value == "higher")

        let later = SyncConflictValue(value: "later", editCount: 3, modifiedAt: Date(timeIntervalSince1970: 30))
        #expect(SyncConflictResolver.winner(local: older, server: later).value == "later")
    }

    @Test
    func `account snapshot canonical round trip keeps stable identity`() throws {
        let usage = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 42,
                windowMinutes: 300,
                resetsAt: Date(timeIntervalSince1970: 200),
                resetDescription: nil),
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 100))
        let payload = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "device-id",
            accountIdentity: "Person@Example.COM",
            displayLabel: "Person",
            usage: usage)
        let decoded = try CanonicalSyncJSON.decode(
            AccountSnapshotSyncPayload.self,
            from: CanonicalSyncJSON.encode(payload))

        #expect(decoded.accountKey == AccountSnapshotSyncPayload.accountKey(for: "person@example.com"))
        #expect(decoded.recordName == payload.recordName)
        #expect(decoded.recordName.hasSuffix("-device-id"))
        #expect(decoded.usage.primary?.usedPercent == 42)
        #expect(decoded.fetchedAt == usage.updatedAt)
    }

    @Test
    func `Grok fleet snapshots omit live reset coupon details`() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let details = try [
            ProviderDetailSection(rows: [
                ProviderDetailSection.Row(
                    label: "Limit Reset Credits",
                    value: "1 available",
                    secondaryValue: "Expires Sep 12"),
                ProviderDetailSection.Row(
                    label: "Plan",
                    value: "SuperGrok"),
            ]),
        ]
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: details,
            grokResetCredits: GrokRateLimitResetCreditsSnapshot(
                expirations: [now.addingTimeInterval(86400)],
                updatedAt: now),
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .grok,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: "SuperGrok"))
        let payload = AccountSnapshotSyncPayload(
            provider: .grok,
            deviceID: "device-id",
            accountIdentity: "grok-account",
            displayLabel: "Grok",
            usage: usage)
        let decoded = try CanonicalSyncJSON.decode(
            AccountSnapshotSyncPayload.self,
            from: CanonicalSyncJSON.encode(payload))

        #expect(payload.usage.grokResetCredits != nil)
        #expect(payload.usage.detailRow(label: "Limit Reset Credits") != nil)
        #expect(decoded.usage.grokResetCredits == nil)
        #expect(decoded.usage.detailRow(label: "Limit Reset Credits") == nil)
        #expect(decoded.usage.detailRow(label: "Plan")?.value == "SuperGrok")
    }

    @Test
    func `non-Grok fleet snapshots preserve same-named reset detail`() throws {
        let provider = try #require(ProviderInstanceID(rawValue: "example-plugin"))
        let details = try [
            ProviderDetailSection(rows: [
                ProviderDetailSection.Row(
                    label: "Limit Reset Credits",
                    value: "Plugin-defined value"),
            ]),
        ]
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: details,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            identity: ProviderIdentitySnapshot(
                providerID: provider,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: nil))
        let payload = AccountSnapshotSyncPayload(
            provider: provider,
            deviceID: "device-id",
            accountIdentity: "plugin-account",
            displayLabel: "Example plugin",
            usage: usage)

        let decoded = try CanonicalSyncJSON.decode(
            AccountSnapshotSyncPayload.self,
            from: CanonicalSyncJSON.encode(payload))

        #expect(decoded.usage.detailRow(label: "Limit Reset Credits")?.value == "Plugin-defined value")
    }

    @Test
    func `slot keyed snapshot names the leftover email keyed CloudKit record`() {
        let payload = Self.claudeSnapshot(accountID: "claude-swap:2", email: "Owner@Example.com")
        let emailKey = AccountSnapshotSyncPayload.accountKey(for: "owner@example.com")

        #expect(payload.emailKeyedPredecessorRecordName() == "snap-claude-\(emailKey)-device-id")
        #expect(payload.recordName != payload.emailKeyedPredecessorRecordName())
    }

    @Test
    func `slot keyed no email snapshot names the leftover synthesized account record`() {
        let payload = Self.claudeSnapshot(accountID: "claude-swap:2", email: "")
        let legacyKey = AccountSnapshotSyncPayload.accountKey(for: "Account 2")

        #expect(payload.emailKeyedPredecessorRecordName() == "snap-claude-\(legacyKey)-device-id")
        #expect(payload.recordName != payload.emailKeyedPredecessorRecordName())
    }

    @Test
    func `tcr slot keyed snapshot retires the leftover email keyed CloudKit record`() throws {
        let tcr = Self.snapshot(
            provider: .claude,
            loginMethod: ClaudeSwapAccountSource.tcr.label,
            accountID: "tcr:2",
            email: "Owner@Example.com")
        let emailKey = AccountSnapshotSyncPayload.accountKey(for: "owner@example.com")
        let predecessor = try #require(tcr.emailKeyedPredecessorRecordName())

        #expect(predecessor == "snap-claude-\(emailKey)-device-id")
        #expect(tcr.recordName != predecessor)
        #expect(
            AccountSnapshotSyncPayload.obsoleteEmailKeyedRecordNames(
                liveSnapshots: [tcr],
                knownRecordNames: [predecessor]) == [predecessor])
    }

    @Test
    func `a slot key whose prefix disagrees with its source names no predecessor`() {
        let mixed = Self.snapshot(
            provider: .claude,
            loginMethod: ClaudeSwapAccountSource.tcr.label,
            accountID: "claude-swap:2",
            email: "owner@example.com")
        let unknown = Self.snapshot(
            provider: .claude,
            loginMethod: "some-future-tool",
            accountID: "some-future-tool:2",
            email: "owner@example.com")

        #expect(mixed.emailKeyedPredecessorRecordName() == nil)
        #expect(unknown.emailKeyedPredecessorRecordName() == nil)
    }

    @Test
    func `email keyed snapshot has no CloudKit predecessor`() {
        let payload = Self.claudeSnapshot(accountID: "owner@example.com", email: "owner@example.com")

        #expect(payload.emailKeyedPredecessorRecordName() == nil)
    }

    @Test
    func `obsolete email keyed names skip live records and unknown CloudKit keys`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let oauth = Self.claudeSnapshot(accountID: "owner@example.com", email: "owner@example.com")
        let predecessor = try #require(slot.emailKeyedPredecessorRecordName())

        #expect(
            AccountSnapshotSyncPayload.obsoleteEmailKeyedRecordNames(
                liveSnapshots: [slot],
                knownRecordNames: [predecessor]) == [predecessor])
        #expect(
            AccountSnapshotSyncPayload.obsoleteEmailKeyedRecordNames(
                liveSnapshots: [slot, oauth],
                knownRecordNames: [predecessor]).isEmpty)
        #expect(
            AccountSnapshotSyncPayload.obsoleteEmailKeyedRecordNames(
                liveSnapshots: [slot],
                knownRecordNames: []).isEmpty)
    }

    @Test
    func `duplicate swap slots sharing a mailbox retire one email keyed record`() throws {
        let first = Self.claudeSnapshot(accountID: "claude-swap:1", email: "shared@example.com")
        let second = Self.claudeSnapshot(accountID: "claude-swap:2", email: "shared@example.com")
        let predecessor = try #require(first.emailKeyedPredecessorRecordName())

        #expect(second.emailKeyedPredecessorRecordName() == predecessor)
        #expect(
            AccountSnapshotSyncPayload.obsoleteEmailKeyedRecordNames(
                liveSnapshots: [first, second],
                knownRecordNames: [predecessor]) == [predecessor])
    }

    @Test
    func `non Claude snapshot does not name an email keyed CloudKit predecessor`() {
        let payload = Self.snapshot(
            provider: .codex,
            loginMethod: "pro",
            accountID: "user-workspace-1",
            email: "owner@example.com")
        let emailKey = AccountSnapshotSyncPayload.accountKey(for: "owner@example.com")
        let leftover = "snap-codex-\(emailKey)-device-id"

        #expect(payload.emailKeyedPredecessorRecordName() == nil)
        #expect(
            AccountSnapshotSyncPayload.obsoleteEmailKeyedRecordNames(
                liveSnapshots: [payload],
                knownRecordNames: [leftover]).isEmpty)
    }

    @Test
    func `claude subscription snapshot does not name an email keyed CloudKit predecessor`() {
        let payload = Self.snapshot(
            provider: .claude,
            loginMethod: "Claude.ai",
            accountID: "user_abc",
            email: "owner@example.com")

        #expect(payload.emailKeyedPredecessorRecordName() == nil)
    }

    @Test
    func `account snapshot ignores retired provider payload keys`() throws {
        let legacy = #"""
        {
          "schemaVersion": 1,
          "provider": "openrouter",
          "deviceID": "device-id",
          "accountKey": "default",
          "fetchedAt": "2026-08-04T12:00:00Z",
          "displayLabel": "OpenRouter",
          "usage": {
            "primary": null,
            "secondary": null,
            "tertiary": null,
            "mimoUsage": {"legacy": true},
            "openRouterUsage": {"balance": 42},
            "sakanaPayAsYouGo": {"creditBalance": 12},
            "clawRouterUsage": {"requestCount": 3},
            "sub2APIUsage": {"kind": "wallet"},
            "wayfinderUsage": {"gatewayStatus": "ok"},
            "cursorRequests": {"used": 3, "limit": 10},
            "zaiUsage": {"legacy": true},
            "zoommateCreditsHistory": {"records": []},
            "minimaxUsage": {"planName": "legacy"},
            "groqConsoleUsage": {"daily": []},
            "deepgramUsage": {"requests": 3},
            "poeUsage": {"daily": []},
            "xaiUsage": {"balanceUSD": 4},
            "kiroUsage": {"creditsRemaining": 4},
            "ampUsage": {"individualCredits": 4},
            "deepseekUsage": {"todayTokens": 4},
            "claudeAdminAPIUsage": {"daily": []},
            "updatedAt": "2026-08-04T12:00:00Z"
          }
        }
        """#

        let decoded = try CanonicalSyncJSON.decode(AccountSnapshotSyncPayload.self, from: legacy)

        #expect(decoded.provider == .openrouter)
        #expect(decoded.usage.details.isEmpty)
        #expect(decoded.usage.updatedAt == decoded.fetchedAt)
    }

    private static func claudeSnapshot(accountID: String, email: String) -> AccountSnapshotSyncPayload {
        self.snapshot(
            provider: .claude,
            loginMethod: ClaudeSwapAccountProjection.sourceLabel,
            accountID: accountID,
            email: email)
    }

    private static func snapshot(
        provider: ProviderInstanceID,
        loginMethod: String,
        accountID: String,
        email: String) -> AccountSnapshotSyncPayload
    {
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 100),
            identity: ProviderIdentitySnapshot(
                providerID: provider,
                accountEmail: email,
                accountOrganization: nil,
                loginMethod: loginMethod,
                accountID: accountID))
        return AccountSnapshotSyncPayload(
            provider: provider,
            deviceID: "device-id",
            accountIdentity: accountID,
            displayLabel: email,
            usage: usage)
    }
}

import CloudKit

struct CloudSyncRecordRebaseTests {
    @Test
    func `copying user fields keeps encrypted fields on the encrypted API surface`() {
        // Regression: allKeys() includes encrypted field names; assigning them through the
        // plain subscript makes CloudKit throw NSInvalidArgumentException and crashed the
        // app while applying fetched records (receiver crash-loop, 2026-08-03).
        let source = CKRecord(recordType: "ProviderIntent", recordID: .init(recordName: "intent-test"))
        source["payload"] = "{}" as CKRecordValue
        source["editCount"] = 3 as CKRecordValue
        source.encryptedValues["apiKey"] = "sk-secret" as CKRecordValue
        source.encryptedValues["cookieHeader"] = "cookie=1" as CKRecordValue

        let server = CKRecord(recordType: "ProviderIntent", recordID: .init(recordName: "intent-test"))
        server["payload"] = "{\"old\":true}" as CKRecordValue
        server["schemaVersion"] = 1 as CKRecordValue
        server.encryptedValues["apiKey"] = "sk-older" as CKRecordValue

        let rebased = CloudSyncEngine.copyUserFields(from: source, onto: server)

        #expect(rebased["payload"] as? String == "{}")
        #expect((rebased["editCount"] as? NSNumber)?.intValue == 3)
        #expect(rebased["schemaVersion"] == nil)
        #expect(rebased.encryptedValues["apiKey"] as? String == "sk-secret")
        #expect(rebased.encryptedValues["cookieHeader"] as? String == "cookie=1")
    }
}

struct CloudSyncSnapshotMigrationDeleteRetryTests {
    @Test
    func `terminal CloudKit delete errors are reported once and not retried`() {
        let zoneID = CloudSyncEngine.zoneID
        func recordID(_ name: String) -> CKRecord.ID {
            CKRecord.ID(recordName: name, zoneID: zoneID)
        }

        let failures: [CKRecord.ID: CKError] = [
            recordID("unknown"): Self.cloudKitError(.unknownItem),
            recordID("denied"): Self.cloudKitError(.permissionFailure),
            recordID("unauth"): Self.cloudKitError(.notAuthenticated),
            recordID("invalid"): Self.cloudKitError(.invalidArguments),
            recordID("network"): Self.cloudKitError(.networkFailure),
            recordID("quota"): Self.cloudKitError(.quotaExceeded, retryAfter: 30),
            recordID("lost"): Self.cloudKitError(.serverResponseLost),
            recordID("temp"): Self.cloudKitError(.accountTemporarilyUnavailable),
        ]

        let retryable = Set(CloudSyncSnapshotMigration.retryableFailedDeletes(failures).map(\.recordName))
        let reported = Set(CloudSyncSnapshotMigration.reportableFailedDeletes(failures).map(\.code))

        #expect(retryable == ["network", "quota", "lost", "temp"])
        #expect(reported == [.permissionFailure, .notAuthenticated, .invalidArguments])
        #expect(CloudSyncSnapshotMigration.retryDelay(for: Self.cloudKitError(.unknownItem)) == nil)
        #expect(CloudSyncSnapshotMigration.retryDelay(for: Self.cloudKitError(.networkFailure)) == 1)
        #expect(CloudSyncSnapshotMigration.retryDelay(for: Self.cloudKitError(.quotaExceeded, retryAfter: 30)) == 30)
        #expect(CloudSyncSnapshotMigration.retryDelay(for: Self.cloudKitError(.serverResponseLost)) == 1)
        #expect(CloudSyncSnapshotMigration.retryDelay(for: Self.cloudKitError(.accountTemporarilyUnavailable)) == 1)
        #expect(CloudSyncSnapshotMigration.retryDelay(for: Self.cloudKitError(.permissionFailure)) == nil)
        #expect(
            CloudSyncSnapshotMigration.finishedFailedDeleteNames(failures) == [
                "unknown", "denied", "unauth", "invalid",
            ])
        #expect(CloudSyncSnapshotMigration.confirmedMissingDeleteNames(failures) == ["unknown"])
    }

    @Test
    func `transient delete failures do not retry live snapshots`() {
        let zoneID = CloudSyncEngine.zoneID
        func recordID(_ name: String) -> CKRecord.ID {
            CKRecord.ID(recordName: name, zoneID: zoneID)
        }

        let failures: [CKRecord.ID: CKError] = [
            recordID("snap-live"): Self.cloudKitError(.networkFailure),
            recordID("snap-obsolete"): Self.cloudKitError(.networkFailure),
            recordID("snap-denied"): Self.cloudKitError(.permissionFailure),
        ]

        let liveNames = CloudSyncSnapshotMigration.liveSnapshotRecordNames(
            pendingRecordNames: ["snap-pending"],
            storedRecordNames: ["snap-confirmed"])
        #expect(liveNames == ["snap-pending", "snap-confirmed"])
        #expect(!liveNames.contains("snap-remote-cache"))

        let retryable = Set(
            CloudSyncSnapshotMigration.retryableFailedDeletes(
                failures,
                liveNames: ["snap-live"]).map(\.recordName))
        #expect(retryable == ["snap-obsolete"])
    }

    private static func cloudKitError(_ code: CKError.Code, retryAfter: TimeInterval? = nil) -> CKError {
        var userInfo: [String: Any] = [:]
        if let retryAfter {
            userInfo[CKErrorRetryAfterKey] = NSNumber(value: retryAfter)
        }
        let nsError = NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: userInfo)
        return CKError(_nsError: nsError)
    }
}

struct CloudSyncSnapshotMigrationSaveThenDeleteTests {
    @Test
    func `authoritative reconciliation protects an email predecessor until its slot replacement saves`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let predecessor = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: slot.deviceID,
            accountIdentity: "owner@example.com",
            displayLabel: "owner@example.com",
            usage: slot.usage)
        let predecessorName = try #require(slot.emailKeyedPredecessorRecordName())
        #expect(predecessor.recordName == predecessorName)

        let reconciliation = CloudSyncSnapshotReconciliation.plan(
            currentSnapshots: [slot],
            persistedSnapshots: [predecessor.recordName: predecessor],
            deviceID: slot.deviceID,
            enabledProviders: [.claude],
            authoritativeProviders: [.claude])
        let obsolete = CloudSyncSnapshotMigration.obsoleteRecordNames(
            liveSnapshots: [slot],
            hashes: [predecessor.recordName: "published"],
            envelope: .init(stateSerialization: nil, encodedSystemFields: [:]))

        #expect(reconciliation.recordNamesToDelete == [predecessor.recordName])
        #expect(obsolete == [predecessor.recordName])
        #expect(
            CloudSyncSnapshotMigration.immediateReconciliationDeletes(
                reconciliation.recordNamesToDelete,
                protecting: obsolete).isEmpty)
    }

    @Test
    func `no email predecessor also waits for its slot replacement save`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "")
        let predecessor = AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: slot.deviceID,
            accountIdentity: "Account 2",
            displayLabel: "Account 2",
            usage: slot.usage)
        let predecessorName = try #require(slot.emailKeyedPredecessorRecordName())
        #expect(predecessor.recordName == predecessorName)

        let reconciliation = CloudSyncSnapshotReconciliation.plan(
            currentSnapshots: [slot],
            persistedSnapshots: [predecessor.recordName: predecessor],
            deviceID: slot.deviceID,
            enabledProviders: [.claude],
            authoritativeProviders: [.claude])
        let obsolete = CloudSyncSnapshotMigration.obsoleteRecordNames(
            liveSnapshots: [slot],
            hashes: [predecessor.recordName: "published"],
            envelope: .init(stateSerialization: nil, encodedSystemFields: [:]))

        #expect(reconciliation.recordNamesToDelete == [predecessor.recordName])
        #expect(obsolete == [predecessor.recordName])
        #expect(
            CloudSyncSnapshotMigration.immediateReconciliationDeletes(
                reconciliation.recordNamesToDelete,
                protecting: obsolete).isEmpty)

        var pending = [slot.recordName: Set([predecessorName])]
        #expect(CloudSyncSnapshotMigration.takeDeletes(forSavedRecordNames: [], pending: &pending).isEmpty)
        #expect(pending[slot.recordName] == [predecessorName])
        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [slot.recordName],
                pending: &pending) == [predecessorName])
        #expect(pending.isEmpty)
    }

    @Test
    func `predecessor deletes wait until the replacement record is saved`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let predecessor = try #require(slot.emailKeyedPredecessorRecordName())
        let obsolete: Set<String> = [predecessor]

        #expect(CloudSyncSnapshotMigration.predecessorNames(for: slot, obsoleteNames: obsolete) == [predecessor])
        #expect(CloudSyncSnapshotMigration.predecessorNames(for: slot, obsoleteNames: []).isEmpty)

        var pending = [slot.recordName: Set([predecessor])]
        #expect(CloudSyncSnapshotMigration.takeDeletes(forSavedRecordNames: [], pending: &pending).isEmpty)
        #expect(pending[slot.recordName] == [predecessor])
        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [slot.recordName],
                pending: &pending) == [predecessor])
        #expect(pending.isEmpty)
    }

    @Test
    func `shared predecessor waits for every slot replacement to save`() throws {
        let first = Self.claudeSnapshot(accountID: "claude-swap:1", email: "shared@example.com")
        let second = Self.claudeSnapshot(accountID: "claude-swap:2", email: "shared@example.com")
        let predecessor = try #require(first.emailKeyedPredecessorRecordName())
        var pending = [
            first.recordName: Set([predecessor]),
            second.recordName: Set([predecessor]),
        ]

        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [first.recordName],
                pending: &pending).isEmpty)
        #expect(pending[second.recordName] == [predecessor])
        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [second.recordName],
                pending: &pending) == [predecessor])
        #expect(pending.isEmpty)
    }

    @Test
    func `failed sibling replacement keeps a shared predecessor after a confirmed save`() throws {
        let first = Self.claudeSnapshot(accountID: "claude-swap:1", email: "shared@example.com")
        let second = Self.claudeSnapshot(accountID: "claude-swap:2", email: "shared@example.com")
        let predecessor = try #require(first.emailKeyedPredecessorRecordName())
        var pending = [
            first.recordName: Set([predecessor]),
            second.recordName: Set([predecessor]),
        ]

        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [first.recordName],
                pending: &pending).isEmpty)
        #expect(pending[second.recordName] == [predecessor])

        var pendingSaveHashes = [second.recordName: "hash-sent"]
        var skipped: [String: String] = [:]
        CloudSyncSnapshotMigration.applyTerminalSaveSkip(
            recordName: second.recordName,
            error: Self.cloudKitError(.permissionFailure),
            pendingSaveHashes: &pendingSaveHashes,
            skippedTerminalReplacementHashes: &skipped)

        #expect(pending[second.recordName] == [predecessor])
        #expect(pendingSaveHashes.isEmpty)
        #expect(skipped[second.recordName] == "hash-sent")
    }

    @Test
    func `already published replacements still delete newly obsolete predecessors`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let predecessor = try #require(slot.emailKeyedPredecessorRecordName())
        var pending: [String: Set<String>] = [:]

        CloudSyncSnapshotMigration.assigningPredecessors(
            [predecessor],
            to: slot.recordName,
            pending: &pending)
        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [slot.recordName],
                pending: &pending) == [predecessor])
        #expect(pending.isEmpty)
    }

    @Test
    func `pending predecessors drop names that are live again`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let predecessor = try #require(slot.emailKeyedPredecessorRecordName())
        var pending = [slot.recordName: Set([predecessor])]

        CloudSyncSnapshotMigration.retainingObsoletePredecessors(
            in: &pending,
            obsoleteNames: [])
        #expect(pending.isEmpty)

        pending = [slot.recordName: [predecessor, "snap-stale"]]
        CloudSyncSnapshotMigration.assigningPredecessors(
            [predecessor],
            to: slot.recordName,
            pending: &pending)
        #expect(pending[slot.recordName] == [predecessor])

        CloudSyncSnapshotMigration.assigningPredecessors([], to: slot.recordName, pending: &pending)
        #expect(pending.isEmpty)
    }

    @Test
    func `restored predecessor deletes wait until live snapshots reconcile`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let predecessor = try #require(slot.emailKeyedPredecessorRecordName())
        var pending = [slot.recordName: Set([predecessor])]

        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [slot.recordName],
                pending: &pending,
                afterLiveSnapshotReconciliation: false).isEmpty)
        #expect(pending[slot.recordName] == [predecessor])
        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [slot.recordName],
                pending: &pending,
                afterLiveSnapshotReconciliation: true) == [predecessor])
        #expect(pending.isEmpty)
    }

    @Test
    func `persisted deletes are cancelled when the predecessor is live again`() throws {
        let slot = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let predecessor = try #require(slot.emailKeyedPredecessorRecordName())

        #expect(
            CloudSyncSnapshotMigration.cancelledPersistedDeletes(
                pendingDeletes: [predecessor, "snap-claude-stale-device-id"],
                liveNames: [predecessor]) == [predecessor])
        #expect(
            CloudSyncSnapshotMigration.cancelledPersistedDeletes(
                pendingDeletes: ["snap-claude-stale-device-id"],
                liveNames: [predecessor]).isEmpty)
        #expect(
            CloudSyncSnapshotMigration.pendingDeletesToRequeue(
                pendingDeletes: [predecessor, "snap-claude-stale-device-id"],
                liveNames: [predecessor]) == ["snap-claude-stale-device-id"])
    }

    @Test
    func `terminally skipped sibling is staged before a confirmed replacement can delete`() throws {
        let first = Self.claudeSnapshot(accountID: "claude-swap:1", email: "shared@example.com")
        let second = Self.claudeSnapshot(accountID: "claude-swap:2", email: "shared@example.com")
        let predecessor = try #require(first.emailKeyedPredecessorRecordName())
        #expect(second.emailKeyedPredecessorRecordName() == predecessor)

        // Reproduce persistence left by the old terminal-skip path: neither sibling
        // currently protects the shared predecessor when the next refresh begins.
        var pending: [String: Set<String>] = [:]
        CloudSyncSnapshotMigration.stagePredecessors(
            for: [first, second],
            obsoleteNames: [predecessor],
            pending: &pending)

        #expect(pending[first.recordName] == [predecessor])
        #expect(pending[second.recordName] == [predecessor])
        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [first.recordName],
                pending: &pending).isEmpty)
        #expect(pending[second.recordName] == [predecessor])
    }

    @Test
    func `removed terminally skipped sibling releases its predecessor guard`() throws {
        let first = Self.claudeSnapshot(accountID: "claude-swap:1", email: "shared@example.com")
        let removed = Self.claudeSnapshot(accountID: "claude-swap:2", email: "shared@example.com")
        let predecessor = try #require(first.emailKeyedPredecessorRecordName())

        // Reproduce the next authoritative refresh after the second slot terminally
        // failed and was removed: first restore the current sibling's guard, then prune
        // the removed replacement's durable mapping.
        var pending = [removed.recordName: Set([predecessor])]
        CloudSyncSnapshotMigration.stagePredecessors(
            for: [first],
            obsoleteNames: [predecessor],
            pending: &pending)

        #expect(
            CloudSyncSnapshotMigration.releasePredecessors(
                forRemovedReplacementNames: [removed.recordName],
                liveNames: [first.recordName],
                pending: &pending).isEmpty)
        #expect(pending[first.recordName] == [predecessor])
        #expect(
            CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: [first.recordName],
                pending: &pending) == [predecessor])
        #expect(pending.isEmpty)

        pending = [removed.recordName: [predecessor]]
        #expect(
            CloudSyncSnapshotMigration.releasePredecessors(
                forRemovedReplacementNames: [removed.recordName],
                liveNames: [],
                pending: &pending) == [predecessor])
        #expect(pending.isEmpty)
    }

    @Test
    func `removed swap guard never deletes a predecessor that is live again`() throws {
        let removed = Self.claudeSnapshot(accountID: "claude-swap:1", email: "owner@example.com")
        let predecessor = try #require(removed.emailKeyedPredecessorRecordName())
        var pending = [removed.recordName: Set([predecessor])]

        #expect(
            CloudSyncSnapshotMigration.releasePredecessors(
                forRemovedReplacementNames: [removed.recordName],
                liveNames: [predecessor],
                pending: &pending).isEmpty)
        #expect(pending.isEmpty)
    }

    @Test
    func `final predecessor deletion boundary covers the topology state matrix`() throws {
        let first = Self.claudeSnapshot(accountID: "claude-swap:1", email: "shared@example.com")
        let second = Self.claudeSnapshot(accountID: "claude-swap:2", email: "shared@example.com")
        let predecessor = try #require(first.emailKeyedPredecessorRecordName())

        struct Scenario {
            let name: String
            let savedNames: [String]
            let hasReconciled: Bool
            let liveNames: Set<String>
            let expectedDeletes: Set<String>
            let expectedPendingReplacement: String?
        }

        let scenarios = [
            Scenario(
                name: "startup has not reconciled live snapshots",
                savedNames: [first.recordName, second.recordName],
                hasReconciled: false,
                liveNames: [],
                expectedDeletes: [],
                expectedPendingReplacement: first.recordName),
            Scenario(
                name: "one shared replacement is still unconfirmed",
                savedNames: [first.recordName],
                hasReconciled: true,
                liveNames: [],
                expectedDeletes: [],
                expectedPendingReplacement: second.recordName),
            Scenario(
                name: "predecessor became live before confirmation arrived",
                savedNames: [first.recordName, second.recordName],
                hasReconciled: true,
                liveNames: [predecessor],
                expectedDeletes: [],
                expectedPendingReplacement: nil),
            Scenario(
                name: "all replacements confirmed and predecessor remains obsolete",
                savedNames: [first.recordName, second.recordName],
                hasReconciled: true,
                liveNames: [],
                expectedDeletes: [predecessor],
                expectedPendingReplacement: nil),
        ]

        for scenario in scenarios {
            var pending = [
                first.recordName: Set([predecessor]),
                second.recordName: Set([predecessor]),
            ]
            let deletes = CloudSyncSnapshotMigration.takeDeletes(
                forSavedRecordNames: scenario.savedNames,
                pending: &pending,
                afterLiveSnapshotReconciliation: scenario.hasReconciled,
                liveNames: scenario.liveNames)

            #expect(deletes == scenario.expectedDeletes, Comment(rawValue: scenario.name))
            if let replacement = scenario.expectedPendingReplacement {
                #expect(pending[replacement] == [predecessor], Comment(rawValue: scenario.name))
            } else {
                #expect(pending.isEmpty, Comment(rawValue: scenario.name))
            }
        }
    }

    @Test
    func `confirmed save hashes replace the previously stored version`() {
        var pending = ["snap-a": "hash-new"]
        var last = ["snap-a": "hash-old", "snap-b": "hash-other"]

        CloudSyncSnapshotMigration.applyConfirmedSaveHashes(
            savedRecordNames: ["snap-a"],
            pendingSaveHashes: &pending,
            lastSnapshotHashes: &last)

        #expect(last["snap-a"] == "hash-new")
        #expect(last["snap-b"] == "hash-other")
        #expect(pending.isEmpty)
    }

    @Test
    func `terminal save skips apply without a predecessor mapping`() {
        var pending = ["snap-new": "hash-sent"]
        var skipped: [String: String] = [:]

        CloudSyncSnapshotMigration.applyTerminalSaveSkip(
            recordName: "snap-new",
            error: Self.cloudKitError(.permissionFailure),
            pendingSaveHashes: &pending,
            skippedTerminalReplacementHashes: &skipped)
        #expect(skipped["snap-new"] == "hash-sent")
        #expect(pending.isEmpty)

        pending = ["snap-new": "hash-sent"]
        skipped = [:]
        CloudSyncSnapshotMigration.applyTerminalSaveSkip(
            recordName: "snap-new",
            error: Self.cloudKitError(.networkFailure),
            pendingSaveHashes: &pending,
            skippedTerminalReplacementHashes: &skipped)
        #expect(skipped.isEmpty)
        #expect(pending["snap-new"] == "hash-sent")
    }

    @Test
    func `newer in-flight snapshot payloads stay pending until confirmed`() throws {
        let older = Self.claudeSnapshot(accountID: "claude-swap:2", email: "owner@example.com")
        let newer = AccountSnapshotSyncPayload(
            provider: older.provider,
            deviceID: older.deviceID,
            accountKey: older.accountKey,
            fetchedAt: Date(timeIntervalSince1970: 200),
            displayLabel: older.displayLabel,
            usage: UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 200),
                identity: older.usage.identity),
            schemaVersion: older.schemaVersion)
        let olderHash = try CanonicalSyncJSON.hash(older)
        let newerHash = try CanonicalSyncJSON.hash(newer)
        #expect(olderHash != newerHash)

        let merged = CloudSyncSnapshotMigration.mergingPendingSnapshots([], with: [newer])
        #expect(merged.map(\.recordName) == [newer.recordName])
        #expect(
            CloudSyncSnapshotMigration.mergingPendingSnapshots([newer], with: [older]).first?.fetchedAt
                == newer.fetchedAt)

        var last = [newer.recordName: olderHash]
        let unpublished = CloudSyncSnapshotMigration.unpublishedFleetSnapshots(
            savedRecordNames: [newer.recordName],
            fleetSnapshots: [newer.recordName: newer],
            lastSnapshotHashes: last)
        #expect(unpublished.map(\.recordName) == [newer.recordName])

        last[newer.recordName] = newerHash
        #expect(
            CloudSyncSnapshotMigration.unpublishedFleetSnapshots(
                savedRecordNames: [newer.recordName],
                fleetSnapshots: [newer.recordName: newer],
                lastSnapshotHashes: last).isEmpty)
    }

    @Test
    func `events and retries do not resume on a retired sync engine`() {
        let original = NSObject()
        #expect(
            CloudSyncLifecycle.isCurrentEngine(
                originatingEngine: ObjectIdentifier(original),
                currentEngine: ObjectIdentifier(original)))
        #expect(
            !CloudSyncLifecycle.isCurrentEngine(
                originatingEngine: ObjectIdentifier(original),
                currentEngine: ObjectIdentifier(NSObject())))
        #expect(
            !CloudSyncLifecycle.isCurrentEngine(
                originatingEngine: ObjectIdentifier(original),
                currentEngine: nil))
        #expect(!CloudSyncLifecycle.isCurrentEngine(originatingEngine: nil, currentEngine: ObjectIdentifier(original)))
        #expect(!CloudSyncLifecycle.isCurrentEngine(originatingEngine: nil, currentEngine: nil))
    }

    private static func cloudKitError(_ code: CKError.Code, retryAfter: TimeInterval? = nil) -> CKError {
        var userInfo: [String: Any] = [:]
        if let retryAfter {
            userInfo[CKErrorRetryAfterKey] = NSNumber(value: retryAfter)
        }
        let nsError = NSError(domain: CKErrorDomain, code: code.rawValue, userInfo: userInfo)
        return CKError(_nsError: nsError)
    }

    private static func claudeSnapshot(accountID: String, email: String) -> AccountSnapshotSyncPayload {
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 100),
            identity: ProviderIdentitySnapshot(
                providerID: .claude,
                accountEmail: email,
                accountOrganization: nil,
                loginMethod: "claude-swap",
                accountID: accountID))
        return AccountSnapshotSyncPayload(
            provider: .claude,
            deviceID: "device-id",
            accountIdentity: accountID,
            displayLabel: email,
            usage: usage)
    }
}
