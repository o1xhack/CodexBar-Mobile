# Memory Trail productivity publisher (Mac only)

Status: in-progress. Baseline: mobile-dev, 2026-12-01. No matching upstream Memory Trail PR found. Existing per-provider snapshots contain account metadata and overwrite in place; they are not a public activity ledger. Keep those containers, readers and payloads unchanged.

Add a default-off, development-visible publisher alongside Mobile settings. Require explicit consent and an identified iCloud account before collecting or transmitting. Use a separate container `iCloud.com.o1xhack.productivity` and private custom zone `ProductivityV1`. Publish only measured tokens, UTC instants or source-calendar days, source kind, opaque identity and correction state. No prompts, labels, paths, raw account or session IDs, or prices. Visits use half-open intervals; a day summary is never allocated to a visit or added to its own detail. Disabling stops collection/publication without a cloud delete. The Memory Trail app is out of scope.

Validate source identity, replay, late conflicts, restart, opt-out and account isolation, plus deployment/readback and signed synthetic write/read. Do not mistake a schema read for a signed app round trip. Record actual delivery and limits before handoff.

## Apple configuration, 2026-12-01

Registered `iCloud.com.o1xhack.productivity` on team `3TUERHN53E`. The production Mac App ID edit was canceled at Apple's profile-invalidation warning; reopening it confirmed only `iCloud.com.o1xhack.codexbar` was assigned. Existing Mac/iOS profiles and the legacy container were not changed. Reopened the isolated `com.o1xhack.codexbar.productivitytest` identifier and verified the new container is its only CloudKit container and App Groups is off.

Validated and imported the schema in Development, retaining the original `Users` type. Reviewed the Production diff before deploying via CloudKit Console: only `ProductivityUsageV1` was added. An independent Production `cktool export-schema` exactly matched the Development export after promotion. This verifies the schema, not runtime access; the first isolated profile failed the local leaf-certificate guard before any synthetic record was written.

With a separate test profile matching the installed Developer ID signing leaf, the `--productivitytest` probe passed against Production: it wrote one fabricated seven-token event to the private zone using the production transport, fetched and verified it by exact ID, deleted it, and confirmed absence. No personal usage or original container was accessed by the probe. This is evidence for the isolated identity only; `com.o1xhack.codexbar` still does not have the new entitlement.

## Released-app baseline (before any signing change)

On 2026-12-01 (PST), the installed Mac 0.85.0.2 wrote to the original Production container. The installed iPhone Air 3.5.0 (262) fetched from CloudKit at 16:14:29. At 16:22:52, :55 and :58 the Mac finished automatic provider saves; the phone logged zone changes within one second of each, and its row for this Mac advanced from one minute ago to five seconds ago. No forced refresh, app installation, setting change or provider probe was needed. This is evidence of live updates on this pair, not a match of a particular provider value or proof of future signing compatibility.

After the isolated Production write/read/delete probe, the same released Mac automatically saved at 17:09:11.528, 17:09:15.307 and 17:09:28.648 PST. The Air fetched nonempty CloudKit changes at 17:09:12.304, 17:09:15.914 and 17:09:29.119. Its row for this Mac also advanced from four minutes ago to seven seconds ago without a manual refresh. This confirms continued live sync on the tested pair without comparing private values or claiming the individual record revisions matched.

## Production publisher and compatibility evidence, 2026-12-01 (PST)

After approval, the formal Mac ID was granted both containers, with the legacy container first. Apple invalidated the old Mac provisioning profile for future signing. A separately named dual-container Developer ID profile signs the successor; no certificate was revoked and no iOS identifier was changed. The formal-ID signed probe wrote, fetched, verified and deleted its synthetic seven-token record in the new Production container and verified absence. Neither probe published personal usage.

After the profile change, the installed 0.85.0.2 was restarted: Air 3.5.0 (262) received nonempty legacy updates from 19:37:11 to 19:37:40. A separately launched, Developer ID-signed 0.85.0.3 candidate then logged legacy sync completions at 20:50:12 and 20:50:14; the same Air received nonempty changes at 20:50:12.343 and 20:50:14.988. The installed app was restored. This was one physical reader and one Mac, not a two-writer convergence test or a latency guarantee. The candidate preceded the scanner cache revision fix; these timestamps are not evidence for a later binary. There is no new iOS build or Memory Trail reader in this release.
