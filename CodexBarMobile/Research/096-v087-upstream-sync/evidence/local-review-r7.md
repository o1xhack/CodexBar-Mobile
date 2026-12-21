Reviewed HEAD `6fe2bcd1b5912da3a94a30be791dbc3b896ed977`.

- **P3 — Moonshot displays a stale name even when synced from a current Mac.** A v0.87 Mac publishes `moonshot` as “Moonshot / Kimi Open Platform.” The new normalizer replaces it with “Moonshot / Kimi API” from the notification catalog, changing the name shown in Usage and widgets. Limit snapshot renaming to explicit legacy aliases so current names pass through. [UsageSnapshot.swift:1286](/Volumes/StudioSSD/Projects/working/apple/CodexBar-upstream-sync-v087-retry/Shared/Models/UsageSnapshot.swift:1286)

VERDICT: FINDINGS (1)
