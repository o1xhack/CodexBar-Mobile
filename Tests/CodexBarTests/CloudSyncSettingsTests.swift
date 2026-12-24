import CloudKit
import CodexBarCore
import CodexBarSync
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
// The serialized suite shares CloudKit fixture state and intentionally keeps
// the fork's configuration/snapshot reconciliation cases in one audit surface.
// swiftlint:disable:next type_body_length
struct CloudSyncSettingsTests {
    @Test(arguments: [
        "success",
        "new-push-failure",
        "old-fetch-failure",
        "confirmation-failure",
        "no-op",
        "delete-failure",
    ])
    func `Direct deletion success recovers only earlier push errors before confirmation`(scenario: String) async {
        struct SyntheticDeletionError: Error {}
        let state = CloudSyncState()
        let lease = CloudSyncEngineLease()
        state.recordError("Old synthetic push failed", scope: .push)
        if scenario == "old-fetch-failure" {
            state.recordError("Old synthetic fetch failed", scope: .fetch)
        }
        var checkpoint: UInt64?
        var fetches = 0
        var completions = 0
        let pushedAt = Date(timeIntervalSince1970: 1000)
        let failure = await CloudSyncDeviceRemoval.run {
            fetches += 1
            if fetches == 2 {
                #expect(state.status.lastSuccessfulPushAt == pushedAt)
                if scenario == "confirmation-failure" { throw SyntheticDeletionError() }
            }
        } delete: {
            if scenario == "no-op" { return false }
            checkpoint = state.errorRevision
            if scenario == "delete-failure" { throw SyntheticDeletionError() }
            if scenario == "new-push-failure" {
                state.recordError("New synthetic push failed", scope: .push)
            }
            return true
        } didDelete: {
            guard let checkpoint else {
                Issue.record("Successful deletion must have a revision checkpoint")
                return
            }
            completions += 1
            lease.finishDeviceDeletion(state: state, startedAt: checkpoint, pushedAt: pushedAt)
        }
        let succeeded = scenario != "no-op" && scenario != "delete-failure"
        #expect(completions == (succeeded ? 1 : 0))
        #expect(state.status.lastSuccessfulPushAt == (succeeded ? pushedAt : nil))
        switch scenario {
        case "new-push-failure": #expect(state.status.lastError == "New synthetic push failed")
        case "old-fetch-failure": #expect(state.status.lastError == "Old synthetic fetch failed")
        case "no-op", "delete-failure": #expect(state.status.lastError == "Old synthetic push failed")
        default: #expect(state.status.lastError == nil)
        }
        if scenario == "confirmation-failure" {
            #expect(failure?.scope == .fetch)
        } else if scenario == "delete-failure" {
            #expect(failure?.scope == .push)
        } else {
            #expect(failure == nil)
        }
    }

    @Test(arguments: [false, true])
    func `a queued deletion commit cannot recover errors after its engine lease is invalidated`(
        replacement: Bool) async
    {
        let state = CloudSyncState()
        let oldLease = CloudSyncEngineLease()
        state.recordError("Old synthetic push failed", scope: .push)
        let checkpoint = state.errorRevision
        let previousPush = Date(timeIntervalSince1970: 500)
        state.status.lastSuccessfulPushAt = previousPush
        // This task cannot enter MainActor until this synchronous segment yields.
        let delayedCommit = Task { @MainActor in
            oldLease.finishDeviceDeletion(
                state: state, startedAt: checkpoint, pushedAt: Date(timeIntervalSince1970: 1000))
        }
        oldLease.invalidate()
        let newLease = replacement ? CloudSyncEngineLease() : nil
        await delayedCommit.value
        #expect(state.status.lastSuccessfulPushAt == previousPush)
        #expect(state.status.lastError == "Old synthetic push failed")
        if let newLease {
            let newPush = Date(timeIntervalSince1970: 2000)
            newLease.finishDeviceDeletion(state: state, startedAt: state.errorRevision, pushedAt: newPush)
            #expect(state.status.lastSuccessfulPushAt == newPush)
            #expect(state.status.lastError == nil)
        }
    }

    @Test
    func `manual fleet refresh is bounded and preserves newly reported failures`() async {
        let state = CloudSyncState()
        state.recordError("Old synthetic error", scope: .fetch)
        var calls = 0
        state.refreshHandler = {
            calls += 1
            #expect(state.status.lastError == "Old synthetic error")
            await state.requestRefresh()
            state.recordError("Synthetic record apply failed", scope: .fetch)
        }
        await state.requestRefresh()
        #expect(calls == 1)
        #expect(!state.isRefreshing)
        #expect(state.status.lastError == "Synthetic record apply failed")
    }

    @Test
    func `successful automatic fetch recovers old fetch errors but preserves failed pushes`() {
        let state = CloudSyncState()
        state.recordError("Synthetic push failed", scope: .push)
        state.recordError("Synthetic fetch failed", scope: .fetch)
        let checkpoint = state.errorRevision
        state.finishErrorRecovery(scope: .fetch, startedAt: checkpoint, succeeded: true)
        #expect(state.status.lastError == "Synthetic push failed")
        state.finishErrorRecovery(scope: .push, startedAt: state.errorRevision, succeeded: true)
        #expect(state.status.lastError == nil)
    }

    @Test
    func `partial save or delete batches cannot recover an earlier push error`() {
        let state = CloudSyncState()
        state.recordError("Synthetic push failed", scope: .push)
        let checkpoint = state.errorRevision
        state.finishErrorRecovery(scope: .push, startedAt: checkpoint, succeeded: false)
        #expect(state.status.lastError == "Synthetic push failed")
        state.recordError("Synthetic delete failed", scope: .push)
        state.finishErrorRecovery(scope: .push, startedAt: checkpoint, succeeded: true)
        #expect(state.status.lastError == "Synthetic delete failed")
        state.finishErrorRecovery(scope: .push, startedAt: state.errorRevision, succeeded: true)
        #expect(state.status.lastError == nil)
    }

    @Test
    func `an overlapping successful push never recovers a newer fetch error`() {
        let state = CloudSyncState()
        state.recordError("Synthetic push failed", scope: .push)
        let checkpoint = state.errorRevision
        state.recordError("Synthetic fetch failed", scope: .fetch)
        state.finishErrorRecovery(scope: .push, startedAt: checkpoint, succeeded: true)
        #expect(state.status.lastError == "Synthetic fetch failed")
    }

    @Test
    func `a fetched record decoding failure survives successful transport completion`() async throws {
        let fixture = try self.makeFixture("fetch-record-error-recovery")
        let state = CloudSyncState()
        let engine = CloudSyncEngine(
            settings: fixture.store,
            state: state,
            persistence: self.makePersistence("fetch-record-error-recovery"),
            initialConfiguration: fixture.store.configSnapshot,
            initialPreferences: fixture.store.syncedPreferences,
            initialIncludeSecrets: false)
        state.recordError("Old synthetic fetch failed", scope: .fetch)
        let checkpoint = state.errorRevision
        let record = CKRecord(recordType: SyncRecordType.preferences.rawValue, recordID: CKRecord.ID(
            recordName: PreferencesSyncPayload.recordName, zoneID: CloudSyncEngine.zoneID))
        record["payload"] = "{not valid synthetic JSON}" as CKRecordValue
        await engine.applyFetchedRecords([record])
        let applyError = try #require(state.status.lastError)
        #expect(applyError != "Old synthetic fetch failed")
        state.finishErrorRecovery(scope: .fetch, startedAt: checkpoint, succeeded: true)
        #expect(state.status.lastError == applyError)

        let retryCheckpoint = state.errorRevision
        record["payload"] = try CanonicalSyncJSON.string(
            PreferencesSyncPayload(preferences: fixture.store.syncedPreferences)) as CKRecordValue
        await engine.applyFetchedRecords([record])
        state.finishErrorRecovery(scope: .fetch, startedAt: retryCheckpoint, succeeded: true)
        #expect(state.status.lastError == nil)
    }

    @Test(arguments: [0, 1, 2])
    func `device removal failures retain the direction of the failed operation`(failedStage: Int) async throws {
        struct SyntheticRemovalError: Error {}
        let state = CloudSyncState()
        var stage = 0
        var completedDeletes = 0
        let failure = try #require(await CloudSyncDeviceRemoval.run {
            defer { stage += 1 }
            if stage == failedStage { throw SyntheticRemovalError() }
        } delete: {
            defer { stage += 1 }
            if stage == failedStage { throw SyntheticRemovalError() }
            completedDeletes += 1
            return true
        })
        #expect(failure.error is SyntheticRemovalError)
        let expectedScope: CloudSyncErrorScope = failedStage == 1 ? .push : .fetch
        #expect(failure.scope == expectedScope)
        #expect(completedDeletes == (failedStage == 2 ? 1 : 0))
        state.recordError("Synthetic removal failure", scope: failure.scope)
        let checkpoint = state.errorRevision
        let otherScope: CloudSyncErrorScope = expectedScope == .fetch ? .push : .fetch
        state.finishErrorRecovery(scope: otherScope, startedAt: checkpoint, succeeded: true)
        #expect(state.status.lastError == "Synthetic removal failure")
        state.finishErrorRecovery(scope: expectedScope, startedAt: checkpoint, succeeded: true)
        #expect(state.status.lastError == nil)
    }

    @Test
    func `device removal skips confirmation fetch when deletion is no longer applicable`() async {
        var fetches = 0
        let failure = await CloudSyncDeviceRemoval.run {
            fetches += 1
        } delete: {
            false
        }
        #expect(failure == nil)
        #expect(fetches == 1)
    }

    @Test
    func `fleet sync uses the fork CloudKit container and state namespace`() {
        #expect(CloudSyncEngine.containerIdentifier == CloudSyncConstants.containerIdentifier)
        #expect(CloudSyncEngine.containerIdentifier == "iCloud.com.o1xhack.codexbar")
        #expect(CloudSyncPersistence.defaultFileURL().path.contains("/com.o1xhack.codexbar/sync/"))
    }

    @Test
    func `sync settings use strict opt in defaults and stay local`() throws {
        let fixture = try self.makeFixture("local-defaults")
        let store = fixture.store

        #expect(!store.macFleetSyncEnabled)
        #expect(store.macFleetSyncIncludeSecrets)
        #expect(store.macFleetSyncSnapshotsEnabled)
        #expect(store.macFleetSyncShowFleetAccounts)
        #expect(UUID(uuidString: store.macFleetSyncDeviceID) != nil)
        #expect(fixture.defaults.string(forKey: "com.codexbar.sync.deviceID") == store.macFleetSyncDeviceID)
        #expect(fixture.defaults.object(forKey: "iCloudSyncDeviceID") == nil)

        store.macFleetSyncEnabled = true
        store.macFleetSyncIncludeSecrets = false
        #expect(fixture.defaults.bool(forKey: "macFleetSyncEnabled"))
        #expect(!fixture.defaults.bool(forKey: "macFleetSyncIncludeSecrets"))
    }

    @Test
    func `preferences subset applies through settings without touching excluded keys`() throws {
        let fixture = try self.makeFixture("preferences")
        let store = fixture.store
        store.debugMenuEnabled = true
        store.macFleetSyncEnabled = true
        var remote = store.syncedPreferences
        remote.statusChecksEnabled = false
        remote.usageBarsShowUsed = true
        remote.costUsageEnabled = true
        remote.preferredCurrencyCode = "EUR"
        remote.refreshFrequency = RefreshFrequency.thirtyMinutes.rawValue
        remote.workdayTickAppearance = WorkdayTickAppearance.highContrast.rawValue

        store.applySyncedPreferences(remote)

        #expect(!store.statusChecksEnabled)
        #expect(store.usageBarsShowUsed)
        #expect(store.costUsageEnabled)
        #expect(store.preferredCurrencyCode == "EUR")
        #expect(store.refreshFrequency == .thirtyMinutes)
        #expect(store.workdayTickAppearance == .highContrast)
        #expect(store.debugMenuEnabled)
        #expect(store.macFleetSyncEnabled)
    }

    @Test
    func `legacy synced preferences without workday appearance decode compatibly`() throws {
        let fixture = try self.makeFixture("legacy-workday-appearance")
        let payload = PreferencesSyncPayload(preferences: fixture.store.syncedPreferences)
        let encoded = try CanonicalSyncJSON.encode(payload)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var preferences = try #require(object["preferences"] as? [String: Any])
        preferences.removeValue(forKey: "workdayTickAppearance")
        object["preferences"] = preferences
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try CanonicalSyncJSON.decode(PreferencesSyncPayload.self, from: legacyData)

        #expect(decoded.preferences.workdayTickAppearance == nil)
    }

    @Test
    func `legacy synced preferences without pace visibility decode compatibly`() throws {
        let fixture = try self.makeFixture("legacy-pace-visible")
        let payload = PreferencesSyncPayload(preferences: fixture.store.syncedPreferences)
        let encoded = try CanonicalSyncJSON.encode(payload)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var preferences = try #require(object["preferences"] as? [String: Any])
        preferences.removeValue(forKey: "paceVisible")
        object["preferences"] = preferences
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try CanonicalSyncJSON.decode(PreferencesSyncPayload.self, from: legacyData)

        #expect(decoded.preferences.paceVisible == nil)

        // An absent key must leave the local value untouched, not reset it.
        fixture.store.paceVisible = false
        fixture.store.applySyncedPreferences(decoded.preferences)
        #expect(fixture.store.paceVisible == false)
    }

    @Test(arguments: [false, true])
    func `watcher detects a config rotation between app load and watcher creation`(
        _ fileInitiallyExists: Bool) async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let loaded = fileInitiallyExists ? Data("original".utf8) : nil
        try Data("rotated".utf8).write(to: url)
        let changes = LockedCounter()
        let watcher = ConfigFileWatcher(fileURL: url, initialData: loaded) { changes.increment() }
        defer { watcher.stop() }
        watcher.start()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while changes.value == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(changes.value == 1)
    }

    @Test
    func `config watcher observes deletion and recreation with identical contents`() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = Data("{}".utf8)
        try original.write(to: url)
        let changes = LockedCounter()
        let watcher = ConfigFileWatcher(fileURL: url, initialData: original) { changes.increment() }
        defer { watcher.stop() }
        try FileManager.default.removeItem(at: url)
        watcher.start()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while changes.value == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(changes.value == 1)
        try original.write(to: url, options: .atomic)
        while changes.value == 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(changes.value == 2)
    }

    @Test
    func `config watcher suppresses self writes and observes external atomic replacement`() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConfigFileWatcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = Data("{\"value\":1}".utf8)
        try original.write(to: url, options: .atomic)
        let changes = LockedCounter()
        let watcher = ConfigFileWatcher(fileURL: url, initialData: original) { changes.increment() }
        defer { watcher.stop() }
        watcher.start()
        try await Task.sleep(for: .milliseconds(150))

        let ownWrite = Data("{\"value\":2}".utf8)
        try ConfigFileWatcher.withAppWrite(ownWrite, watcher: watcher) {
            try ownWrite.write(to: url, options: .atomic)
        }
        try await Task.sleep(for: .milliseconds(350))
        #expect(changes.value == 0)

        try Data("{\"value\":3}".utf8).write(to: url, options: .atomic)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while changes.value == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(changes.value >= 1)
    }

    @Test
    func `app writes still execute without an active watcher and failed writes remain observable`() async throws {
        enum Failure: Error { case write }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = Data("original".utf8)
        let replacement = Data("replacement".utf8)
        try ConfigFileWatcher.withAppWrite(original, watcher: nil) { try original.write(to: url) }
        let values = WatchedConfigValues()
        let watcher = ConfigFileWatcher(fileURL: url, initialData: original) {
            if let data = try? Data(contentsOf: url) {
                values.append(data)
            }
        }
        defer { watcher.stop() }
        #expect(throws: Failure.self) {
            try ConfigFileWatcher.withAppWrite(replacement, watcher: watcher) { throw Failure.write }
        }
        try replacement.write(to: url, options: .atomic)
        watcher.start()
        for _ in 0..<100 where !values.snapshot.contains(replacement) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(values.snapshot.contains(replacement))
        watcher.stop()
        try ConfigFileWatcher.withAppWrite(original, watcher: watcher) { try original.write(to: url) }
        #expect(try Data(contentsOf: url) == original)
    }

    @Test
    func `external config edits can restore contents previously written by the app`() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        let original = Data("a".utf8)
        let external = Data("b".utf8)
        try original.write(to: url, options: .atomic)
        let values = WatchedConfigValues()
        let watcher = ConfigFileWatcher(fileURL: url, initialData: original) {
            if let data = try? Data(contentsOf: url) {
                values.append(data)
            }
        }
        defer { watcher.stop() }
        try ConfigFileWatcher.withAppWrite(original, watcher: watcher) {
            try original.write(to: url, options: .atomic)
        }
        watcher.start()
        for _ in 0..<100 where !values.snapshot.contains(external) {
            let handle = try FileHandle(forWritingTo: url)
            try handle.write(contentsOf: external)
            try handle.close()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(values.snapshot.contains(external))
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: original)
        try handle.close()
        for _ in 0..<100 where !values.snapshot.contains(original) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(values.snapshot.contains(original))
    }

    @Test(arguments: [false, true])
    func `atomic replacement during a watcher callback is observed after rearming`(
        fileInitiallyExists: Bool) async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        if fileInitiallyExists { try Data("initial".utf8).write(to: url, options: .atomic) }
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let values = WatchedConfigValues()
        let writes = WatchedConfigValues()
        let watcher = ConfigFileWatcher(
            fileURL: url, initialData: fileInitiallyExists ? Data("initial".utf8) : nil)
        {
            guard let data = try? Data(contentsOf: url) else { return }
            values.append(data)
            if data == first {
                do {
                    try second.write(to: url, options: .atomic)
                    writes.append(second)
                } catch {
                    writes.append(Data(error.localizedDescription.utf8))
                }
            }
        }
        defer { watcher.stop() }
        watcher.start()
        try first.write(to: url, options: .atomic)
        for _ in 0..<100 where writes.snapshot.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!writes.snapshot.isEmpty)
        #expect(writes.snapshot.allSatisfy { $0 == second })
        #expect(values.snapshot.contains(first))
        for _ in 0..<100 where !values.snapshot.contains(second) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(values.snapshot.contains(second))
        #expect(try Data(contentsOf: url) == second)
    }

    @Test
    func `replacement before watcher registration keeps subsequent in place edits observable`() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("config.json")
        try Data("initial".utf8).write(to: url, options: .atomic)
        let first = Data("first".utf8)
        let second = Data("second".utf8)
        let third = Data("third!".utf8)
        let values = WatchedConfigValues()
        let registrations = WatchedConfigValues()
        let errors = WatchedConfigValues()
        let watcher = ConfigFileWatcher(
            fileURL: url,
            initialData: Data("initial".utf8),
            beforeRegistrationForTesting: {
                guard registrations.snapshot.isEmpty else { return }
                registrations.append(first)
                do {
                    try first.write(to: url, options: .atomic)
                } catch {
                    errors.append(Data(error.localizedDescription.utf8))
                }
            },
            changeHandler: {
                guard let data = try? Data(contentsOf: url) else { return }
                values.append(data)
                if data == first {
                    do {
                        try second.write(to: url, options: .atomic)
                    } catch {
                        errors.append(Data(error.localizedDescription.utf8))
                    }
                }
            })
        defer { watcher.stop() }
        watcher.start()
        for _ in 0..<100 where !values.snapshot.contains(second) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(errors.snapshot.isEmpty)
        #expect(values.snapshot.contains(first))
        try #require(values.snapshot.contains(second))

        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: third)
        try handle.close()
        for _ in 0..<100 where !values.snapshot.contains(third) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(values.snapshot.contains(third))
        #expect(try Data(contentsOf: url) == third)
    }

    @Test
    func `sync persistence never writes encrypted provider secrets and uses private permissions`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudSyncPersistenceTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("engine-state.json")
        let persistence = CloudSyncPersistence(fileURL: fileURL)
        let config = ProviderConfig(id: .openai, apiKey: "SENTINEL-SECRET")
        let recordID = CKRecord.ID(
            recordName: ProviderIntentPayload.recordName(for: config.id),
            zoneID: CloudSyncEngine.zoneID)
        let record = CKRecord(recordType: SyncRecordType.providerIntent.rawValue, recordID: recordID)
        record["payload"] = try CanonicalSyncJSON.string(ProviderIntentPayload(config: config)) as CKRecordValue
        record.encryptedValues[ProviderIntentSecretField.apiKey.rawValue] = config.apiKey as CKRecordValue?

        var envelope = CloudSyncPersistence.Envelope(stateSerialization: nil, encodedSystemFields: [:])
        CloudSyncPersistence.cacheSystemFields(of: record, in: &envelope)
        try persistence.save(envelope)
        let loaded = persistence.load()
        let bytes = try Data(contentsOf: fileURL)
        let contents = try #require(String(bytes: bytes, encoding: .utf8))
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)

        #expect(!contents.contains("SENTINEL-SECRET"))
        #expect(loaded.encodedSystemFields[recordID.recordName] != nil)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test
    func `legacy sync persistence defaults dirty state to clean`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudSyncPersistenceLegacyTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("engine-state.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("""
        {
          "encodedSystemFields": {},
          "recordMetadata": {},
          "suppressedEnableIntents": [],
          "fleetDevices": {},
          "fleetSnapshots": {}
        }
        """.utf8).write(to: fileURL)

        let envelope = CloudSyncPersistence(fileURL: fileURL).load()

        #expect(envelope.dirtyProviders.isEmpty)
        #expect(!envelope.preferencesDirty)
        #expect(envelope.snapshotDeletionRecordNames.isEmpty)
        #expect(envelope.snapshotDeletionCancellationRecordNames.isEmpty)
        #expect(envelope.snapshotOwnershipKnownRecordNames.isEmpty)
        #expect(envelope.snapshotTokenAccountIDs.isEmpty)
        #expect(envelope.pendingSnapshotDeletes.isEmpty)
        #expect(envelope.pendingPredecessorDeletes.isEmpty)
    }

    @Test
    func `pending snapshot deletes survive persistence round trip`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudSyncPendingDeletesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("engine-state.json")
        let persistence = CloudSyncPersistence(fileURL: fileURL)
        var envelope = CloudSyncPersistence.Envelope(stateSerialization: nil, encodedSystemFields: [:])
        envelope.pendingSnapshotDeletes = ["snap-claude-old-device-id"]
        try persistence.save(envelope)

        #expect(persistence.load().pendingSnapshotDeletes == ["snap-claude-old-device-id"])
    }

    @Test
    func `pending predecessor deletes survive persistence round trip`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudSyncPendingPredecessorsTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("engine-state.json")
        let persistence = CloudSyncPersistence(fileURL: fileURL)
        var envelope = CloudSyncPersistence.Envelope(stateSerialization: nil, encodedSystemFields: [:])
        envelope.pendingPredecessorDeletes = ["snap-claude-slot-device-id": ["snap-claude-old-device-id"]]
        try persistence.save(envelope)

        #expect(
            persistence.load().pendingPredecessorDeletes["snap-claude-slot-device-id"] == [
                "snap-claude-old-device-id",
            ])
    }

    @Test
    func `relaunch with cached fleet records and clean dirty set queues no configuration records`() {
        let metadata = CloudSyncPersistence.RecordMetadata(
            recordType: SyncRecordType.providerIntent.rawValue,
            schemaVersion: CodexBarSyncSchema.currentVersion,
            editCount: 4,
            modifiedAt: Date())
        let envelope = CloudSyncPersistence.Envelope(
            stateSerialization: nil,
            encodedSystemFields: [:],
            recordMetadata: [ProviderIntentPayload.recordName(for: .claude): metadata])

        let recordNames = CloudSyncDirtyState.configurationRecordNamesToQueue(
            envelope: envelope,
            configuredProviders: [.claude, .codex])

        #expect(recordNames.isEmpty)
    }

    @Test
    func `portable imports are local edits while remote preferences do not echo`() async throws {
        let fixture = try self.makeFixture("portable-preferences")
        let persistence = self.makePersistence("portable-preferences")
        let engine = CloudSyncEngine(
            settings: fixture.store,
            state: CloudSyncState(),
            persistence: persistence,
            initialConfiguration: fixture.store.configSnapshot,
            initialPreferences: fixture.store.syncedPreferences,
            initialIncludeSecrets: fixture.store.macFleetSyncIncludeSecrets)
        var remote = fixture.store.syncedPreferences
        remote.hidePersonalInfo.toggle()
        let record = CKRecord(recordType: SyncRecordType.preferences.rawValue, recordID: CKRecord.ID(
            recordName: PreferencesSyncPayload.recordName, zoneID: CloudSyncEngine.zoneID))
        record["payload"] = try CanonicalSyncJSON.string(PreferencesSyncPayload(preferences: remote)) as CKRecordValue
        await engine.applyFetchedRecords([record])
        engine.localUserPreferencesDidChange(fixture.store.syncedPreferences)
        #expect(!persistence.load().preferencesDirty)

        var document = PreferencesDocument()
        try document.set("hidePersonalInfo", !remote.hidePersonalInfo)
        try fixture.store.importPreferences(document)
        engine.localUserPreferencesDidChange(fixture.store.syncedPreferences)
        #expect(persistence.load().preferencesDirty)
    }

    @Test
    func `queued preferences import at coordinator startup becomes a local edit`() async throws {
        let fixture = try self.makeFixture("queued-preferences")
        let persistence = self.makePersistence("queued-preferences")
        var document = PreferencesDocument()
        try document.set("hidePersonalInfo", !fixture.store.hidePersonalInfo)
        try document.queueImport(in: fixture.defaults)
        let coordinator = CloudSyncCoordinator(settings: fixture.store, persistence: persistence)
        coordinator.start()
        defer { coordinator.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !persistence.load().preferencesDirty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(persistence.load().preferencesDirty)
        #expect(fixture.defaults.data(forKey: PreferencesDocument.pendingImportKey) == nil)
    }

    @Test
    func `local provider edit queues exactly that provider`() throws {
        let fixture = try self.makeFixture("dirty-provider")
        let persistence = self.makePersistence("dirty-provider")
        let initial = fixture.store.configSnapshot
        let engine = CloudSyncEngine(
            settings: fixture.store,
            state: CloudSyncState(),
            persistence: persistence,
            initialConfiguration: initial,
            initialPreferences: fixture.store.syncedPreferences,
            initialIncludeSecrets: fixture.store.macFleetSyncIncludeSecrets)
        var updated = initial
        var claude = try #require(updated.providerConfig(for: .claude))
        claude.extrasEnabled = !(claude.extrasEnabled ?? false)
        updated.setProviderConfig(claude)

        engine.localUserConfigurationDidChange(updated)

        let envelope = persistence.load()
        let recordNames = CloudSyncDirtyState.configurationRecordNamesToQueue(
            envelope: envelope,
            configuredProviders: updated.providers.map(\.id))
        #expect(recordNames == [ProviderIntentPayload.recordName(for: .claude)])
    }

    @Test
    func `CLI style file edit queues exactly that provider`() async throws {
        let fixture = try self.makeFixture("dirty-file-provider")
        let persistence = self.makePersistence("dirty-file-provider")
        let coordinator = CloudSyncCoordinator(settings: fixture.store, persistence: persistence)
        coordinator.start()
        defer { coordinator.stop() }
        var updated = fixture.store.configSnapshot
        var claude = try #require(updated.providerConfig(for: .claude))
        claude.extrasEnabled = !(claude.extrasEnabled ?? false)
        updated.setProviderConfig(claude)
        try fixture.store.configStore.save(updated)

        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while persistence.load().dirtyProviders.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(fixture.store.configSnapshot.providerConfig(for: .claude)?.extrasEnabled == claude.extrasEnabled)

        let envelope = persistence.load()
        let recordNames = CloudSyncDirtyState.configurationRecordNamesToQueue(
            envelope: envelope,
            configuredProviders: updated.providers.map(\.id))
        #expect(recordNames == [ProviderIntentPayload.recordName(for: .claude)])
    }

    @Test
    func `config apply emits exactly one notification for its origin`() throws {
        let fixture = try self.makeFixture("config-origin-notification")
        let localFileNotifications = LockedCounter()
        let externalSyncNotifications = LockedCounter()
        let center = NotificationCenter.default
        let localToken = center.addObserver(
            forName: .codexbarLocalConfigFileDidChange,
            object: fixture.store,
            queue: nil)
        { _ in localFileNotifications.increment() }
        let externalToken = center.addObserver(
            forName: .codexbarExternalProviderConfigDidChange,
            object: fixture.store,
            queue: nil)
        { _ in externalSyncNotifications.increment() }
        defer {
            center.removeObserver(localToken)
            center.removeObserver(externalToken)
        }

        fixture.store.applyExternalConfig(
            fixture.store.configSnapshot,
            reason: "local-file",
            origin: .localFile)
        #expect(localFileNotifications.value == 1)
        #expect(externalSyncNotifications.value == 0)

        fixture.store.applyExternalConfig(
            fixture.store.configSnapshot,
            reason: "external-sync",
            origin: .externalSync)
        #expect(localFileNotifications.value == 1)
        #expect(externalSyncNotifications.value == 1)
    }

    @Test
    func `machine local provider edit does not become dirty`() throws {
        let fixture = try self.makeFixture("machine-local-provider")
        let persistence = self.makePersistence("machine-local-provider")
        let initial = fixture.store.configSnapshot
        let engine = CloudSyncEngine(
            settings: fixture.store,
            state: CloudSyncState(),
            persistence: persistence,
            initialConfiguration: initial,
            initialPreferences: fixture.store.syncedPreferences,
            initialIncludeSecrets: fixture.store.macFleetSyncIncludeSecrets)
        var updated = initial
        var claude = try #require(updated.providerConfig(for: .claude))
        claude.claudeSwapExecutablePath = "/machine-only/claude-swap"
        updated.setProviderConfig(claude)

        engine.localUserConfigurationDidChange(updated)

        #expect(persistence.load().dirtyProviders.isEmpty)
    }

    @Test
    func `empty fleet bootstrap dirties every configured provider and preferences`() {
        var envelope = CloudSyncPersistence.Envelope(stateSerialization: nil, encodedSystemFields: [:])

        CloudSyncDirtyState.markBootstrapDirtyIfNeeded(
            configuredProviders: [.claude, .codex],
            envelope: &envelope)

        #expect(envelope.dirtyProviders == [UsageProvider.claude.rawValue, UsageProvider.codex.rawValue])
        #expect(envelope.preferencesDirty)
    }

    @Test
    func `successful saves clear dirty while failed saves keep it`() {
        var envelope = CloudSyncPersistence.Envelope(
            stateSerialization: nil,
            encodedSystemFields: [:],
            dirtyProviders: [UsageProvider.claude.rawValue, UsageProvider.codex.rawValue],
            preferencesDirty: true)

        CloudSyncDirtyState.clearSavedRecords(
            [ProviderIntentPayload.recordName(for: .claude), PreferencesSyncPayload.recordName],
            envelope: &envelope)

        #expect(envelope.dirtyProviders == [UsageProvider.codex.rawValue])
        #expect(!envelope.preferencesDirty)
        #expect(envelope.dirtyProviders.contains(UsageProvider.codex.rawValue))
    }

    @Test
    func `remote provider apply writes config without becoming dirty`() async throws {
        let fixture = try self.makeFixture("remote-provider")
        let persistence = self.makePersistence("remote-provider")
        let initial = fixture.store.configSnapshot
        let coordinator = CloudSyncCoordinator(settings: fixture.store, persistence: persistence)
        coordinator.start()
        defer { coordinator.stop() }
        try fixture.store.configStore.save(initial)
        try await Task.sleep(for: .milliseconds(500))
        let engine = CloudSyncEngine(
            settings: fixture.store,
            state: CloudSyncState(),
            persistence: persistence,
            initialConfiguration: initial,
            initialPreferences: fixture.store.syncedPreferences,
            initialIncludeSecrets: fixture.store.macFleetSyncIncludeSecrets)
        var remoteConfig = try #require(initial.providerConfig(for: .claude))
        remoteConfig.extrasEnabled = !(remoteConfig.extrasEnabled ?? false)
        let recordID = CKRecord.ID(
            recordName: ProviderIntentPayload.recordName(for: .claude),
            zoneID: CloudSyncEngine.zoneID)
        let record = CKRecord(recordType: SyncRecordType.providerIntent.rawValue, recordID: recordID)
        record["payload"] = try CanonicalSyncJSON.string(ProviderIntentPayload(config: remoteConfig)) as CKRecordValue

        await engine.applyFetchedRecords([record])
        try await Task.sleep(for: .milliseconds(500))

        let savedConfig = try #require(try fixture.store.configStore.load())
        #expect(savedConfig.providerConfig(for: .claude)?.extrasEnabled == remoteConfig.extrasEnabled)
        #expect(persistence.load().dirtyProviders.isEmpty)
    }

    @Test
    func `remote provider account removal creates a durable snapshot tombstone`() async throws {
        let fixture = try self.makeFixture("remote-account-removal")
        let persistence = self.makePersistence("remote-account-removal")
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Remote account",
            token: "test-token",
            addedAt: 1000,
            lastUsed: nil)
        var initial = fixture.store.configSnapshot
        var openAI = try #require(initial.providerConfig(for: .openai))
        openAI.tokenAccounts = ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0)
        initial.setProviderConfig(openAI)
        fixture.store.applyExternalConfig(initial, reason: "seed")
        let snapshot = Self.snapshot(
            provider: .openai,
            accountKey: "removed",
            deviceID: fixture.store.macFleetSyncDeviceID)
        try persistence.save(.init(
            stateSerialization: nil,
            encodedSystemFields: [:],
            snapshotOwnershipKnownRecordNames: [snapshot.recordName],
            snapshotTokenAccountIDs: [snapshot.recordName: account.id],
            fleetSnapshots: [snapshot.recordName: snapshot]))
        let engine = CloudSyncEngine(
            settings: fixture.store,
            state: CloudSyncState(),
            persistence: persistence,
            initialConfiguration: initial,
            initialConfigurationRevision: fixture.store.configRevision,
            initialPreferences: fixture.store.syncedPreferences,
            initialIncludeSecrets: fixture.store.macFleetSyncIncludeSecrets)
        var remoteConfig = openAI
        remoteConfig.tokenAccounts = nil
        let recordID = CKRecord.ID(
            recordName: ProviderIntentPayload.recordName(for: .openai),
            zoneID: CloudSyncEngine.zoneID)
        let record = CKRecord(recordType: SyncRecordType.providerIntent.rawValue, recordID: recordID)
        record["payload"] = try CanonicalSyncJSON.string(ProviderIntentPayload(config: remoteConfig)) as CKRecordValue
        record.encryptedValues[ProviderIntentSecretField.tokenAccounts.rawValue] = "" as CKRecordValue

        await engine.applyFetchedRecords([record])

        #expect(fixture.store.tokenAccounts(for: .openai).isEmpty)
        #expect(persistence.load().snapshotDeletionRecordNames == [snapshot.recordName])
    }

    @Test
    func `external config reload reconciles removed account snapshots`() async throws {
        let fixture = try self.makeFixture("external-account-removal")
        let persistence = self.makePersistence("external-account-removal")
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "External account",
            token: "test-token",
            addedAt: 1000,
            lastUsed: nil)
        var initial = fixture.store.configSnapshot
        var openAI = try #require(initial.providerConfig(for: .openai))
        openAI.tokenAccounts = ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0)
        initial.setProviderConfig(openAI)
        fixture.store.applyExternalConfig(initial, reason: "seed")
        let snapshot = Self.snapshot(
            provider: .openai,
            accountKey: "removed",
            deviceID: fixture.store.macFleetSyncDeviceID)
        try persistence.save(.init(
            stateSerialization: nil,
            encodedSystemFields: [:],
            snapshotOwnershipKnownRecordNames: [snapshot.recordName],
            snapshotTokenAccountIDs: [snapshot.recordName: account.id],
            fleetSnapshots: [snapshot.recordName: snapshot]))
        let coordinator = CloudSyncCoordinator(
            settings: fixture.store,
            state: CloudSyncState(),
            persistence: persistence)
        coordinator.start(startEngine: false)
        defer { coordinator.stop() }
        var external = initial
        openAI.tokenAccounts = nil
        external.setProviderConfig(openAI)

        fixture.store.applyExternalConfig(external, reason: "file-reload")

        for _ in 0..<50 where !persistence.load().snapshotDeletionRecordNames.contains(snapshot.recordName) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(persistence.load().snapshotDeletionRecordNames == [snapshot.recordName])

        fixture.store.applyExternalConfig(initial, reason: "file-restore")

        for _ in 0..<50
            where !persistence.load().snapshotDeletionCancellationRecordNames.contains(snapshot.recordName)
        {
            try await Task.sleep(for: .milliseconds(20))
        }
        let restoredEnvelope = persistence.load()
        #expect(restoredEnvelope.snapshotDeletionRecordNames.isEmpty)
        #expect(restoredEnvelope.snapshotDeletionCancellationRecordNames == [snapshot.recordName])
    }

    @Test
    func `missing desired record drains its pending save`() {
        let recordID = CKRecord.ID(recordName: "stale", zoneID: CloudSyncEngine.zoneID)
        let change = CKSyncEngine.PendingRecordZoneChange.saveRecord(recordID)
        var pending: Set<CKSyncEngine.PendingRecordZoneChange> = [change]

        var hashes = [recordID.recordName: "stale-hash", "unrelated": "other-hash"]
        let record = CloudSyncBatchRecordProvider.record(
            for: recordID, desiredRecords: [:], pendingSaveHashes: &hashes)
        {
            pending.remove($0)
        }

        #expect(record == nil)
        #expect(pending.isEmpty)
        #expect(hashes == ["unrelated": "other-hash"])
    }

    @Test
    func `authoritative snapshot reconciliation deletes only stale records from the current device`() {
        let current = Self.snapshot(accountKey: "current", deviceID: "this-mac")
        let stale = Self.snapshot(accountKey: "removed", deviceID: "this-mac")
        let remote = Self.snapshot(accountKey: "remote", deviceID: "other-mac")
        let persisted = [
            current.recordName: current,
            stale.recordName: stale,
            remote.recordName: remote,
        ]

        let plan = CloudSyncSnapshotReconciliation.plan(
            currentSnapshots: [current],
            persistedSnapshots: persisted,
            deviceID: "this-mac",
            enabledProviders: [.codex],
            authoritativeProviders: [.codex])

        #expect(plan.recordNamesToDelete == [stale.recordName])
        #expect(plan.recordNamesToCancelPendingDeletes == [current.recordName])
    }

    @Test
    func `non authoritative empty snapshot publication preserves last good records`() {
        let first = Self.snapshot(accountKey: "first", deviceID: "this-mac")
        let second = Self.snapshot(accountKey: "second", deviceID: "this-mac")
        let remote = Self.snapshot(accountKey: "remote", deviceID: "other-mac")
        let persisted = [
            first.recordName: first,
            second.recordName: second,
            remote.recordName: remote,
        ]

        let plan = CloudSyncSnapshotReconciliation.plan(
            currentSnapshots: [],
            persistedSnapshots: persisted,
            deviceID: "this-mac",
            enabledProviders: [.codex],
            authoritativeProviders: [])

        #expect(plan.recordNamesToDelete.isEmpty)
    }

    @Test
    func `provider refresh failure makes snapshot publication non authoritative`() throws {
        let fixture = try self.makeFixture("snapshot-authority")
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: fixture.store)
        let snapshot = Self.snapshot(provider: .openai, accountKey: "current", deviceID: "this-mac")

        #expect(store.cloudSyncAuthoritativeSnapshotProviders(
            [snapshot],
            successfulRefreshProviders: [.openai]) == [.openai])

        store.errors[.openai] = "transient network failure"
        #expect(store.cloudSyncAuthoritativeSnapshotProviders(
            [snapshot],
            successfulRefreshProviders: [.openai]).isEmpty)

        store.errors[.openai] = nil
        #expect(store.cloudSyncAuthoritativeSnapshotProviders([snapshot], successfulRefreshProviders: []).isEmpty)

        let unrelated = Self.snapshot(provider: .claude, accountKey: "unrelated", deviceID: "this-mac")
        #expect(store.cloudSyncAuthoritativeSnapshotProviders(
            [snapshot, unrelated],
            successfulRefreshProviders: [.openai]) == [.openai])
    }

    @Test
    func `suppressed provider fetch failure does not issue snapshot authority`() async throws {
        let fixture = try self.makeFixture("snapshot-suppressed-failure")
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: fixture.store)
        store.snapshots[.openai] = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 1000))
        store._test_providerFetchOutcomeOverride = { _ in
            ProviderFetchOutcome(
                result: .failure(URLError(.timedOut)),
                attempts: [])
        }

        let source = await store.refreshProviderForSnapshotPublication(.openai, allowDisabled: true)

        #expect(source == nil)
        #expect(store.errors[.openai] == nil)
        #expect(store.providerSnapshotPublicationSources[.openai] == nil)
    }

    @Test
    func `snapshot publication keeps fetch revision and advances provider generation`() async throws {
        let fixture = try self.makeFixture("snapshot-publication-source")
        fixture.store.macFleetSyncEnabled = true
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: fixture.store)
        store._test_providerFetchOutcomeOverride = { _ in
            ProviderFetchOutcome(
                result: .success(ProviderFetchResult(
                    usage: UsageSnapshot(
                        primary: nil,
                        secondary: nil,
                        updatedAt: Date(timeIntervalSince1970: 2000)),
                    credits: nil,
                    dashboard: nil,
                    sourceLabel: "fixture",
                    strategyID: "fixture",
                    strategyKind: .apiToken)),
                attempts: [])
        }

        let refreshSource = await store.refreshProviderForSnapshotPublication(.openai, allowDisabled: true)
        let source = try #require(refreshSource)
        fixture.store.providerConfigRevisions[.openai, default: 0] &+= 1
        store._test_widgetSnapshotSaveOverride = { _ in }
        let events = UsageSnapshotPublicationEventRecorder()
        defer { events.stop() }

        store.persistWidgetSnapshot(reason: "authoritative-test", successfulRefreshes: [.openai: source])
        store.persistWidgetSnapshot(reason: "non-authoritative-test")

        let recorded = events.values
        #expect(recorded.count == 2)
        let first = try #require(recorded.first)
        let second = try #require(recorded.last)
        #expect(first.providerConfigRevisions[.openai] == source.configRevision)
        #expect(first.providerConfigRevisions[.openai] != fixture.store.providerConfigRevision(for: .openai))
        #expect(first.providerPublicationGenerations[.openai] == 1)
        #expect(first.authoritativeProviders == [.openai])
        #expect(second.providerPublicationGenerations[.openai] == 2)
        #expect(second.authoritativeProviders.isEmpty)
    }

    @Test
    func `successful custom plugin refresh can publish destructive authority`() throws {
        let fixture = try self.makeFixture("plugin-snapshot-publication")
        fixture.store.macFleetSyncEnabled = true
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: fixture.store)
        let pluginID = try #require(ProviderInstanceID(rawValue: "publication-test"))
        store.snapshots[pluginID] = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 25,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil),
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 2000))
        let source = ProviderSnapshotPublicationSource(
            provider: pluginID,
            refreshGeneration: 1,
            configRevision: fixture.store.providerInstanceConfigRevision(for: pluginID))
        store.providerSnapshotPublicationSources[pluginID] = source
        store._test_widgetSnapshotSaveOverride = { _ in }
        let events = UsageSnapshotPublicationEventRecorder()
        defer { events.stop() }

        store.persistWidgetSnapshot(
            reason: "plugin-authoritative-test",
            successfulRefreshes: [pluginID: source])

        let event = try #require(events.values.last)
        #expect(event.authoritativeProviders == [pluginID])
        #expect(event.providerConfigRevisions[pluginID] == source.configRevision)
        #expect(event.providerPublicationGenerations[pluginID] == 1)
    }

    @Test
    func `stale provider revision cannot restore snapshot authority after configuration change`() {
        let accepted = CloudSyncSnapshotPublicationRevisionGate.acceptedProviders(
            claimedProviders: [.openai, .claude],
            sourceRevisions: [.openai: 4, .claude: 7],
            currentRevisions: [.openai: 5, .claude: 7])

        #expect(accepted == [.claude])
    }

    @Test
    func `older provider publication generation cannot overwrite newer pending data`() {
        let accepted = CloudSyncSnapshotPublicationGenerationGate.acceptedProviders(
            claimedProviders: [.openai, .claude],
            sourceGenerations: [.openai: 8, .claude: 4],
            latestAcceptedGenerations: [.openai: 9, .claude: 4])

        #expect(accepted == [.claude])
    }

    @Test
    func `stale provider event preserves newer pending provider slices`() {
        let currentOpenAI = Self.snapshot(provider: .openai, accountKey: "current", deviceID: "this-mac")
        let staleOpenAI = Self.snapshot(provider: .openai, accountKey: "stale", deviceID: "this-mac")
        let currentClaude = Self.snapshot(provider: .claude, accountKey: "current", deviceID: "this-mac")
        let openAIAccountID = UUID()
        let claudeAccountID = UUID()

        let plan = CloudSyncPendingSnapshotPublicationReconciliation.plan(
            state: .init(
                snapshots: [currentOpenAI],
                authoritativeProviders: [.openai],
                tokenAccountIDsByRecordName: [currentOpenAI.recordName: openAIAccountID],
                providerConfigRevisions: [.openai: 5]),
            incoming: .init(
                snapshots: [staleOpenAI, currentClaude],
                authoritativeProviders: [.openai, .claude],
                tokenAccountIDsByRecordName: [
                    staleOpenAI.recordName: UUID(),
                    currentClaude.recordName: claudeAccountID,
                ],
                providerConfigRevisions: [.openai: 4, .claude: 7]),
            currentProviderConfigRevisions: [.openai: 5, .claude: 7])

        #expect(Set(plan.snapshots.map(\.recordName)) == [currentOpenAI.recordName, currentClaude.recordName])
        #expect(plan.authoritativeProviders == [.openai, .claude])
        #expect(plan.tokenAccountIDsByRecordName[currentOpenAI.recordName] == openAIAccountID)
        #expect(plan.tokenAccountIDsByRecordName[currentClaude.recordName] == claudeAccountID)
        #expect(plan.providerConfigRevisions == [.openai: 5, .claude: 7])

        let fallbackReplacement = CloudSyncPendingSnapshotPublicationReconciliation.plan(
            state: .init(
                snapshots: [currentOpenAI],
                authoritativeProviders: [.openai],
                tokenAccountIDsByRecordName: [currentOpenAI.recordName: openAIAccountID],
                providerConfigRevisions: [.openai: 5]),
            incoming: .init(
                snapshots: [currentOpenAI],
                authoritativeProviders: [.openai],
                tokenAccountIDsByRecordName: [:],
                providerConfigRevisions: [.openai: 5]),
            currentProviderConfigRevisions: [.openai: 5])
        #expect(fallbackReplacement.tokenAccountIDsByRecordName.isEmpty)
    }

    @Test
    func `partial same revision publication preserves complete pending provider slice`() {
        let first = Self.snapshot(provider: .openai, accountKey: "first", deviceID: "this-mac")
        let second = Self.snapshot(provider: .openai, accountKey: "second", deviceID: "this-mac")
        let firstAccountID = UUID()
        let secondAccountID = UUID()

        let plan = CloudSyncPendingSnapshotPublicationReconciliation.plan(
            state: .init(
                snapshots: [first, second],
                authoritativeProviders: [.openai],
                tokenAccountIDsByRecordName: [
                    first.recordName: firstAccountID,
                    second.recordName: secondAccountID,
                ],
                providerConfigRevisions: [.openai: 5]),
            incoming: .init(
                snapshots: [first],
                authoritativeProviders: [],
                tokenAccountIDsByRecordName: [:],
                providerConfigRevisions: [.openai: 5]),
            currentProviderConfigRevisions: [.openai: 5])

        #expect(Set(plan.snapshots.map(\.recordName)) == [first.recordName, second.recordName])
        #expect(plan.authoritativeProviders == [.openai])
        #expect(plan.tokenAccountIDsByRecordName[first.recordName] == nil)
        #expect(plan.tokenAccountIDsByRecordName[second.recordName] == secondAccountID)
        #expect(plan.providerConfigRevisions == [.openai: 5])
    }

    @Test
    func `snapshot publication carries local token account ownership without changing the wire payload`() throws {
        let fixture = try self.makeFixture("snapshot-token-owner")
        fixture.store.addTokenAccount(provider: .openai, label: "person@example.com", token: "test-token")
        let account = try #require(fixture.store.tokenAccounts(for: .openai).first)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: fixture.store)
        let usage = UsageSnapshot(
            primary: nil,
            secondary: nil,
            updatedAt: Date(timeIntervalSince1970: 1000),
            identity: ProviderIdentitySnapshot(
                providerID: .openai,
                accountEmail: account.label,
                accountOrganization: nil,
                loginMethod: nil))
        store.accountSnapshots[.openai] = [TokenAccountUsageSnapshot(
            account: account,
            snapshot: usage,
            error: nil,
            sourceLabel: nil,
            cacheKey: "test")]

        let publication = store.cloudSyncAccountSnapshotPublication()
        let payload = try #require(publication.snapshots.first)

        #expect(publication.tokenAccountIDsByRecordName[payload.recordName] == account.id)
        #expect(payload.displayLabel == account.displayName)
    }

    @Test
    func `removing and restoring a token account scopes the durable deletion intent to its record`() {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "removed@example.com",
            token: "test-token",
            addedAt: 1000,
            lastUsed: nil)
        let populatedConfig = ProviderConfig(
            id: .openai,
            enabled: true,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0))
        let emptyConfig = ProviderConfig(id: .openai, enabled: true)
        let removedSnapshot = Self.snapshot(
            provider: .openai,
            accountKey: "removed",
            deviceID: "this-mac",
            displayLabel: account.label)
        let fallbackSnapshot = Self.snapshot(
            provider: .openai,
            accountKey: "fallback",
            deviceID: "this-mac",
            displayLabel: account.label)
        let persisted = [
            removedSnapshot.recordName: removedSnapshot,
            fallbackSnapshot.recordName: fallbackSnapshot,
        ]

        let removed = CloudSyncSnapshotConfigurationReconciliation.plan(
            previousConfigs: [.openai: populatedConfig],
            currentConfig: CodexBarConfig(providers: [emptyConfig]),
            state: .init(
                candidateSnapshots: persisted,
                ownershipKnownRecordNames: Set(persisted.keys),
                tokenAccountIDsByRecordName: [removedSnapshot.recordName: account.id],
                deviceID: "this-mac",
                pendingRecordNames: []))
        #expect(removed.pendingRecordNames == [removedSnapshot.recordName])
        #expect(removed.recordNamesToDelete == [removedSnapshot.recordName])
        #expect(removed.recordNamesToCancel.isEmpty)
        #expect(!removed.recordNamesToDelete.contains(fallbackSnapshot.recordName))

        let restored = CloudSyncSnapshotConfigurationReconciliation.plan(
            previousConfigs: [.openai: emptyConfig],
            currentConfig: CodexBarConfig(providers: [populatedConfig]),
            state: .init(
                candidateSnapshots: persisted,
                ownershipKnownRecordNames: Set(persisted.keys),
                tokenAccountIDsByRecordName: [removedSnapshot.recordName: account.id],
                deviceID: "this-mac",
                pendingRecordNames: removed.pendingRecordNames))
        #expect(restored.pendingRecordNames.isEmpty)
        #expect(restored.recordNamesToDelete.isEmpty)
        #expect(restored.recordNamesToCancel == [removedSnapshot.recordName])
        #expect(restored.providersRequiringFreshAuthority.isEmpty)
    }

    @Test
    func `persisted ownership repairs an offline account removal on relaunch`() {
        let removedAccountID = UUID()
        let removedSnapshot = Self.snapshot(
            provider: .openai,
            accountKey: "removed",
            deviceID: "this-mac")

        let plan = CloudSyncSnapshotConfigurationReconciliation.plan(
            previousConfigs: [:],
            currentConfig: CodexBarConfig(providers: [ProviderConfig(id: .openai, enabled: true)]),
            state: .init(
                candidateSnapshots: [removedSnapshot.recordName: removedSnapshot],
                ownershipKnownRecordNames: [removedSnapshot.recordName],
                tokenAccountIDsByRecordName: [removedSnapshot.recordName: removedAccountID],
                deviceID: "this-mac",
                pendingRecordNames: []))

        #expect(plan.pendingRecordNames == [removedSnapshot.recordName])
        #expect(plan.recordNamesToDelete == [removedSnapshot.recordName])
        #expect(plan.providersRequiringFreshAuthority == [.openai])
    }

    @Test
    func `legacy ownership backfill requires a stable account key and preserves same label fallback`() {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Primary account",
            token: "test-token",
            addedAt: 1000,
            lastUsed: nil,
            externalIdentifier: "actual-account-id-from-provider")
        let populatedConfig = ProviderConfig(
            id: .claude,
            enabled: true,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0))
        let removedSnapshot = Self.snapshot(
            provider: .claude,
            accountKey: AccountSnapshotSyncPayload.accountKey(for: "actual-account-id-from-provider"),
            deviceID: "this-mac",
            displayLabel: account.label)
        let fallbackSnapshot = Self.snapshot(
            provider: .claude,
            accountKey: "oauth-fallback",
            deviceID: "this-mac",
            displayLabel: account.label)

        let plan = CloudSyncSnapshotConfigurationReconciliation.plan(
            previousConfigs: [.claude: populatedConfig],
            currentConfig: CodexBarConfig(providers: [ProviderConfig(id: .claude, enabled: true)]),
            state: .init(
                candidateSnapshots: [
                    removedSnapshot.recordName: removedSnapshot,
                    fallbackSnapshot.recordName: fallbackSnapshot,
                ],
                ownershipKnownRecordNames: [],
                tokenAccountIDsByRecordName: [:],
                deviceID: "this-mac",
                pendingRecordNames: []))

        #expect(plan.recordNamesToDelete == [removedSnapshot.recordName])
        #expect(!plan.recordNamesToDelete.contains(fallbackSnapshot.recordName))
        #expect(plan.ownershipKnownRecordNames.contains(removedSnapshot.recordName))
        #expect(!plan.ownershipKnownRecordNames.contains(fallbackSnapshot.recordName))
        #expect(plan.tokenAccountIDsByRecordName[removedSnapshot.recordName] == account.id)
    }

    @Test
    func `queued snapshot is tombstoned when its account is removed before the throttle publishes`() {
        let account = ProviderTokenAccount(
            id: UUID(),
            label: "Queued account",
            token: "test-token",
            addedAt: 1000,
            lastUsed: nil)
        let queuedSnapshot = Self.snapshot(
            provider: .openai,
            accountKey: "queued",
            deviceID: "this-mac",
            displayLabel: account.label)
        let previous = ProviderConfig(
            id: .openai,
            enabled: true,
            tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0))

        let plan = CloudSyncSnapshotConfigurationReconciliation.plan(
            previousConfigs: [.openai: previous],
            currentConfig: CodexBarConfig(providers: [ProviderConfig(id: .openai, enabled: true)]),
            state: .init(
                candidateSnapshots: [queuedSnapshot.recordName: queuedSnapshot],
                ownershipKnownRecordNames: [queuedSnapshot.recordName],
                tokenAccountIDsByRecordName: [queuedSnapshot.recordName: account.id],
                deviceID: "this-mac",
                pendingRecordNames: []))

        #expect(plan.pendingRecordNames == [queuedSnapshot.recordName])
        #expect(plan.recordNamesToDelete == [queuedSnapshot.recordName])
        #expect(plan.providersRequiringFreshAuthority == [.openai])
    }

    @Test
    func `stale removed account publication stays blocked while fallback snapshot remains publishable`() {
        let removedAccountID = UUID()
        let removedSnapshot = Self.snapshot(
            provider: .claude,
            accountKey: "removed",
            deviceID: "this-mac")
        let fallbackSnapshot = Self.snapshot(
            provider: .claude,
            accountKey: "fallback",
            deviceID: "this-mac")

        let plan = CloudSyncSnapshotDeletionIntentReconciliation.plan(
            snapshots: [removedSnapshot, fallbackSnapshot],
            tokenAccountIDsByRecordName: [removedSnapshot.recordName: removedAccountID],
            authoritativeProviders: [.claude],
            activeTokenAccountIDs: [],
            pendingRecordNames: [removedSnapshot.recordName])

        #expect(plan.pendingRecordNames == [removedSnapshot.recordName])
        #expect(plan.recordNamesToCancel.isEmpty)
        #expect(plan.blockedRecordNames == [removedSnapshot.recordName])
        #expect(plan.providersRequiringFreshAuthority == [.claude])
    }

    @Test
    func `disabled provider deletion removes current device records but preserves the fleet`() {
        let first = Self.snapshot(accountKey: "first", deviceID: "this-mac")
        let second = Self.snapshot(accountKey: "second", deviceID: "this-mac")
        let remote = Self.snapshot(accountKey: "remote", deviceID: "other-mac")
        let persisted = [
            first.recordName: first,
            second.recordName: second,
            remote.recordName: remote,
        ]

        let plan = CloudSyncSnapshotReconciliation.plan(
            currentSnapshots: [first],
            persistedSnapshots: persisted,
            deviceID: "this-mac",
            enabledProviders: [],
            authoritativeProviders: [])

        #expect(plan.recordNamesToDelete == [first.recordName, second.recordName])
        #expect(plan.recordNamesToCancelPendingDeletes.isEmpty)
        #expect(!plan.recordNamesToDelete.contains(remote.recordName))
    }

    @Test
    func `quota backoff doubles to one hour and resets after success`() {
        var backoff = CloudSyncQuotaRetryState()

        #expect(backoff.nextDelay(serverRetryAfter: 120) == 120)
        #expect(backoff.nextDelay(serverRetryAfter: 999) == 240)
        #expect(backoff.nextDelay(serverRetryAfter: nil) == 480)
        for _ in 0..<10 {
            _ = backoff.nextDelay(serverRetryAfter: nil)
        }
        #expect(backoff.nextDelay(serverRetryAfter: nil) == 3600)

        backoff.reset()
        #expect(backoff.nextDelay(serverRetryAfter: 30) == 30)
    }

    @Test
    func `delegate events leave callback context before engine work and stay ordered`() async {
        let queue = CloudSyncDelegateEventQueue()
        let recorder = CloudSyncDelegateEventRecorder()

        let inheritedCallbackContext = await withCheckedContinuation { continuation in
            CloudSyncDelegateCallbackContext.$isActive.withValue(true) {
                queue.enqueue {
                    continuation.resume(returning: CloudSyncDelegateCallbackContext.isActive)
                }
            }
        }

        #expect(!inheritedCallbackContext)

        await withCheckedContinuation { continuation in
            queue.enqueue {
                try? await Task.sleep(for: .milliseconds(50))
                await recorder.append(1)
            }
            queue.enqueue {
                await recorder.append(2)
                continuation.resume()
            }
        }

        #expect(await recorder.values == [1, 2])
    }

    func makeFixture(_ name: String) throws -> (store: SettingsStore, defaults: UserDefaults) {
        let suite = "CloudSyncSettingsTests-\(name)"
        let defaults = InMemoryUserDefaults()
        let store = testSettingsStore(suiteName: suite, userDefaults: defaults)
        return (store, defaults)
    }

    func makePersistence(_ name: String) -> CloudSyncPersistence {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudSyncDirtyTests-\(name)-\(UUID().uuidString)", isDirectory: true)
        return CloudSyncPersistence(fileURL: directory.appendingPathComponent("engine-state.json"))
    }

    static func snapshot(
        provider: UsageProvider = .codex,
        accountKey: String,
        deviceID: String,
        displayLabel: String = "person@example.com") -> AccountSnapshotSyncPayload
    {
        AccountSnapshotSyncPayload(
            provider: provider.instanceID,
            deviceID: deviceID,
            accountKey: accountKey,
            fetchedAt: Date(timeIntervalSince1970: 1000),
            displayLabel: displayLabel,
            usage: UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date(timeIntervalSince1970: 1000)))
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        self.lock.withLock { self.storage }
    }

    func increment() {
        self.lock.withLock { self.storage += 1 }
    }
}

private final class UsageSnapshotPublicationEventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UsageSnapshotsDidChangeEvent] = []
    private var token: NSObjectProtocol?

    init() {
        self.token = NotificationCenter.default.addObserver(
            forName: .codexbarUsageSnapshotsDidChange,
            object: nil,
            queue: nil)
        { [weak self] notification in
            guard let event = notification.object as? UsageSnapshotsDidChangeEvent else { return }
            self?.lock.withLock { self?.storage.append(event) }
        }
    }

    var values: [UsageSnapshotsDidChangeEvent] {
        self.lock.withLock { self.storage }
    }

    func stop() {
        if let token {
            NotificationCenter.default.removeObserver(token)
            self.token = nil
        }
    }

    deinit {
        self.stop()
    }
}

private enum CloudSyncDelegateCallbackContext {
    @TaskLocal static var isActive = false
}

private actor CloudSyncDelegateEventRecorder {
    private(set) var values: [Int] = []

    func append(_ value: Int) {
        self.values.append(value)
    }
}

private final class WatchedConfigValues: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Data] = []

    var snapshot: [Data] {
        self.lock.withLock { self.values }
    }

    func append(_ data: Data) {
        self.lock.withLock { self.values.append(data) }
    }
}
