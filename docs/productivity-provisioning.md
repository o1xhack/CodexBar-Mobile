# Memory Trail publisher: Mac provisioning and acceptance

The fork Mac publisher (`com.o1xhack.codexbar`, team `3TUERHN53E`) needs two containers. Keep `iCloud.com.o1xhack.codexbar` first for compatibility. Add `iCloud.com.o1xhack.productivity` to the **main Mac app only**. Do not grant the widget, CLI, iOS app, or upstream Mac app this capability. Entitlement authorization is distinct from the user's consent to publish.

1. In Developer Portal → Certificates, Identifiers & Profiles → Identifiers → iCloud Containers, find (or register once) `iCloud.com.o1xhack.productivity` on the specified team. Container registration is permanent. Under the existing fork Mac App ID → iCloud → Configure, **add** that container without clearing existing associations. Stop if Apple requires revoking an existing Developer ID identity or profile. Verify both associations after saving.
2. Create a separately named **Developer ID Application** provisioning profile for this App ID and the existing signing certificate. Do not replace, delete, or regenerate `Provisioning/CodexBar_Dev.provisionprofile` in place. Store the successor outside version control. No certificate or private-key export is necessary. Check the downloaded profile's team, exact App ID, Production environment, both containers, expiry, and signing certificate.
3. For an identity-signed local Mac package, set `CODEXBAR_SIGNING=identity` and `CODEXBAR_PRODUCTIVITY_PROFILE=/absolute/path/to/successor.provisionprofile`, then run `Scripts/package_app.sh release`. Here `release` is a build configuration, **not** authorization to notarize or publish. With the profile variable unset, the old single-container signing path remains available. The variable does not enable collection or user consent. Inspect the signed app's entitlements (`codesign -d --entitlements - <app>`) and embedded profile; an ad hoc signature is not evidence of CloudKit access.
4. Review `Scripts/cloudkit/productivity.ckdb` against the publisher's record keys, field types and reader predicates. Export the dedicated container's existing schema first; stop if an import would remove unrelated changes. For team `3TUERHN53E` and container `iCloud.com.o1xhack.productivity` only, run `cktool validate-schema`, then `cktool import-schema` in **Development**. Inspect a Development export, then use **CloudKit Console → Schema → Deploy Changes to Production** for this container. Review the entire promotion diff. Never use `Scripts/cloudkit/deploy_schema.sh` for this feature: it targets the legacy container. `ProductivityV1` is a per-account private zone created at runtime, not a schema deployment.
5. Independently run `xcrun cktool export-schema --team-id 3TUERHN53E --container-id iCloud.com.o1xhack.productivity --environment production`. Compare the `ProductivityUsageV1` fields, indexes and grants to the reviewed file. An export shows schema, not records or signed application access.
6. Run the signed synthetic probe below. Record schema readback and the signed app round trip as separate results.

Future consumer: once separately provisioned, `com.o1xhack.MemoryTrail` needs the productivity container, **not** the CodexBar container. Do not change its entitlements, extensions or profiles as part of Mac publisher packaging.

## Isolated Productivity test identity (no changes to the real publisher)

For an isolated infrastructure test, provision the explicit Mac App ID `com.o1xhack.codexbar.productivitytest` on team `3TUERHN53E`. Associate **only** `iCloud.com.o1xhack.productivity` and issue a separately named Developer ID profile for the existing signing certificate. Do not associate `iCloud.com.o1xhack.codexbar`, add any App Group, or configure legacy KVS. The signed test app requests no App Group or KVS entitlement. A generic team KVS wildcard in an Apple profile is not copied into the app. This mode does not need the real publisher’s successor profile or use the packaging script.

Offline checks: `python3 -B Scripts/cloudkit/test_productivity_probe.py` and `python3 Scripts/cloudkit/productivity_probe.py --productivitytest --dry-run`. Neither performs a signed live probe.

Once the dedicated schema has been verified in **Production** and the Mac is signed into the intended test iCloud account:

```bash
export CODEXBAR_PRODUCTIVITY_TEST_PROFILE=/absolute/path/to/productivitytest.provisionprofile
mkdir -p -m 700 "$HOME/.codexbar-secrets/productivity-acceptance"
receipt="$HOME/.codexbar-secrets/productivity-acceptance/productivitytest.json"
python3 Scripts/cloudkit/productivity_probe.py --productivitytest --run "$receipt"
# Recovery only, after the original process exits and only if its receipt remains:
python3 Scripts/cloudkit/productivity_probe.py --productivitytest --cleanup "$receipt"
```

Both modes use the same private zone and production writer; each write uses a fresh synthetic ID. Cleanup requires the original identity mode and account. A live pass labeled `com.o1xhack.codexbar.productivitytest` proves only the isolated identity’s access; it does **not** prove the final publisher’s entitlements, profile or signed candidate.

## Final publisher identity: signed Production acceptance (no install or release)

From the repository root, `python3 Scripts/cloudkit/productivity_probe.py --dry-run` compiles the real publisher transport and exercises the event encoder/decoder and a mismatched fixture in memory. It uses neither an Apple signing identity nor CloudKit network access. It is **not** a Production success.

After the Production schema readback and profile checks above, use a Mac signed into the intended **test iCloud account**. Set `CODEXBAR_PRODUCTIVITY_PROFILE` to the absolute successor profile path. Pick a durable, private local directory outside the repo/iCloud Drive for the receipt; it must survive a disconnect or process interruption.

```bash
mkdir -p -m 700 "$HOME/.codexbar-secrets/productivity-acceptance"
receipt="$HOME/.codexbar-secrets/productivity-acceptance/run.json"
python3 Scripts/cloudkit/productivity_probe.py --run "$receipt"
# If interrupted or failed and a receipt exists, wait for any in-flight run to finish,
# restore the same account/network, then recover this one ID before starting a new run:
python3 Scripts/cloudkit/productivity_probe.py --cleanup "$receipt"
```

The wrapper builds a disposable app with the exact fork bundle ID. It decodes the embedded profile, checks both container grants, verifies the Developer ID signature/team and signed entitlements, and matches the leaf signing certificate against the profile before launch. It invokes the executable directly; it never starts the installed CodexBar or its source collectors. The caller must have the matching Developer ID identity with its private key in the local Keychain; do not export that key.

`--run` requires a **new** receipt path. After an exact-ID absence check, it saves a random nonce and salted account hash before invoking the actual `ProductivityCloudTransport.publish` with one fabricated seven-token event at `2000-01-01T00:00:00Z`. It fetches that one `ProductivityUsageV1` from the private `ProductivityV1` zone, checks its type, keys and values, deletes only a matching fixture, and checks absence. The zone may be created and is never deleted. Neither mode enumerates private records. A consumer could briefly see the test event; prefer a dedicated test account. A failed run with a receipt does not prove that the write failed: retain the receipt and use `--cleanup`. A cleanup pass means only **fixture absent for this account**, not write/read success. A successful command removes its receipt. Never run cleanup concurrently with the original process.

## Can Xcode register the container?

[Apple documents an additive interactive path](https://developer.apple.com/documentation/xcode/configuring-icloud-services): in **Signing & Capabilities → iCloud**, Xcode's `+` registers and selects a new container; selected checkboxes associate containers with the target App ID. With automatic signing, first inspect the currently selected team, explicit Mac App ID and existing containers; keep every current association selected. Do not repurpose the iOS or widget targets. For this SwiftPM Mac main app the repository has no matching Xcode app target. The Developer Portal workflow above is preferable.

`xcodebuild -help` states that `-allowProvisioningUpdates` on an automatically signed target can **create and update profiles, App IDs and certificates**; on a manually signed target it only downloads profiles. There is no documented additive-only container switch, signing-change preview, or guarantee that a temporary target preserves unseen associations. Do not run a speculative automatic-signing build against the live fork ID. Use an authenticated Portal session to inspect its existing associations and add only the requested one; Xcode capability registration is neither Production schema promotion nor a signed acceptance test.
