# CI Policy — Fast Review, One Final Gate

This is a fork-owned policy. Preserve it when merging `steipete/CodexBar`.
Upstream workflow changes may be adopted deliberately, but must not replace
this trigger model as an incidental merge-conflict resolution.

## Required trigger model

| Stage | Workflow | What runs |
| --- | --- | --- |
| Every PR update | `PR Fast Checks` (`pr-fast.yml`) | portable lint, repository checks, CI-policy guard |
| PR merged to `mobile-dev` | `Final CI` (`ci.yml`) | lint plus only the macOS/Linux matrices selected by the merged diff |
| Trusted `upstream-sync/*` merge | `Final CI` | verifies the published upstream tag/checks, then reuses upstream heavy CI |
| Desktop/Omarchy paths merged to `mobile-dev` | `Linux desktop and Omarchy` (`omarchy.yml`) | path-filtered Qt desktop builds on both Linux architectures |
| Exceptional/risky change | `Final CI` manual dispatch | complete macOS and Linux matrices |
| Release | release workflows and `docs/RELEASE-CHECKLIST.md` | local build/test, signing, notarization, Sparkle and release verification |

PR review commits must not launch macOS Swift-test shards or dual-architecture
Linux builds. Review can iterate as many times as needed while `PR Fast Checks`
provides the inexpensive syntax, lint and repository-contract signal.

## Final-CI path selection

- `Sources/`, root `Shared/`, `Tests/` and package manifests select macOS tests.
- `CodexBarCore`, `CodexBarCLI`, `CSQLite3`, package manifests and `TestsLinux`
  select Linux CLI tests.
- iOS-only, docs, appcast, release metadata and workflow-only changes rely on
  the fast portable checks and do not start cold macOS/Linux runners.
- An empty or unclassifiable diff is handled conservatively by running both.
- Manual `full=true` always runs both matrices.

## macOS test step follows upstream

The fork owns the *trigger model*, not the way tests are batched. Keeping
`ci.yml` wholesale during upstream merges once left the fork on isolated test
groups of one suite (`CODEXBAR_TEST_GROUP_SIZE=1`) after upstream moved to
groups of 8 (v0.70) and two direct workers (v0.74); as the suite grew, every
Final CI from 2026-10-14 hit the 80 minute step limit and needed reruns
although no test failed.

- The `Swift Test` step uses upstream's batching: `CODEXBAR_TEST_GROUP_SIZE=8`
  and `./Scripts/test.sh --direct-workers 2`, with the 120s suite deadline.
  The fork keeps its six-shard matrix and the default retry of non-timeout
  failures.
- During every upstream sync, diff upstream's `swift-test-macos` job against
  the fork's and adopt test-execution changes (batching, workers, timeouts,
  caches) unless they conflict with the trigger model above.
- A shard that times out without a failing test is a CI capacity problem to
  fix in this step, not something to rerun indefinitely.

## Swift 6.2 compatibility capacity and targeted reruns

`ci.yml` still requires the Swift 6.2 compatibility build whenever macOS tests
are selected, and the aggregate gate still requires its success. The build lives
in the reusable `macos-compatibility.yml` workflow, which also supports an explicit
manual dispatch with a pinned `source_ref`. This lets a capacity repair validate
only the failed compatibility check while retaining completed matrix evidence.
It never runs on PR updates and is not a replacement for the normal matrices.

Since the v0.87 sync, upstream builds and tests only with Xcode 27, and its test
sources need the Swift 6.4 compiler. `swift-test-macos` therefore runs on the
GitHub-hosted `xcode-27` image, and the compatibility job builds the app and CLI
products (`swift build`) without test targets, keeping the `Package.swift`
Swift 6.2 tools-version claim and the Xcode 26 CLI release build honest.

The job allows 60 minutes: the v0.79 fork build had no compiler errors but reached
only 3313/3365 build steps before the previous 30-minute limit cancelled it.
The Swift/Xcode version, build command, cache key and target coverage are unchanged.
A release records both the original matrix and the successful targeted repair;
a cancelled check is never recorded as a pass.

## Upstream-sync reuse

An `upstream-sync/*` merge may skip the duplicate heavy remote matrices only
when automation verifies all of the following:

1. `version.env` contains a valid `UPSTREAM_VERSION`.
2. That tag is a published, non-prerelease `steipete/CodexBar` release.
3. The upstream tag commit is an ancestor of the merged fork commit.
4. Every reported upstream check run is completed with a `success` conclusion.

Missing, pending, cancelled, neutral, skipped, or failing checks are not
reusable evidence. If any evidence is missing or the GitHub API is unavailable,
Final CI falls back to the normal path-selected matrices. Reusing upstream CI
does not waive fork-specific local testing: conflict resolutions,
Shared/Sync/CloudKit/iOS, versioning and release behavior still follow
`AGENTS.md` and the release checklist before merge/release.

## Protection against regression

`Scripts/check_ci_policy.sh` runs inside portable lint and enforces:

- `pr-fast.yml` is the only workflow that handles PR update events;
- `omarchy.yml` covers desktop and Omarchy changes pushed to `mobile-dev` after merge;
- `ci.yml` listens only to PR `closed`, not `synchronize`;
- the PR workflow contains no macOS runner, Swift build/test or Linux matrix;
- this policy remains routed through `AGENTS.md` and the Git workflow skill.

Its regression suite covers mapping, scalar, inline-list, and block-list forms
of both `pull_request` and `pull_request_target`, so equivalent YAML syntax
cannot bypass the fork policy.

Because the guard runs on every PR update, an upstream workflow that introduces
another PR trigger cannot silently restore the expensive per-commit behavior.
Resolve such conflicts by preserving this fork policy and deliberately porting
only useful upstream job implementation changes.
