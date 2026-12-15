# Rounds — Claude Context

Rounds is an **iOS game for medical students** (USMLE Step 1 prep). It's a Wordle-style clinical case diagnosis game: progressive hints reveal details about a patient case, players guess the diagnosis.

> **Multiplatform:** Rounds is also a web app sharing one Supabase backend. Before touching anything that saves player data, reads content, or adds a feature, read `PLATFORM_CONTRACT.md`: writes go through the same server functions the web uses, content comes from the server, and new features ship behind an `app_config` switch.

## Quick Facts

- **Platform:** iOS 18+, SwiftUI, SwiftData, Swift 6
- **Monetization:** RevenueCat — entitlement `"Rounds Pro"` (monthly/yearly/lifetime)
- **Analytics:** PostHog via `AnalyticsManager.swift`
- **Version:** 1.6 (`MARKETING_VERSION` in project.pbxproj; must match the version open in App Store Connect or the upload step fails)

## Gameplay

- 5 hints per case (each wrong guess reveals next hint)
- 5 guesses max
- Score: 500 − 100/guess − 50/extra hint (first hint free)
- **Daily Case** — from `public.daily_cases`, looked up on the **device's local date** (not the server's; Postgres `current_date` is UTC). Falls back to the legacy seeded pick for unscheduled days.
- **Random Case**, **Browse Cases**

## Key Files

| File | Role |
|------|------|
| `Rounds/CaseStore.swift` | Case library loader — Supabase, cached to disk, bundled JSON seed |
| `Rounds/Content/*.json` | Bundled library seed, exported by `tools/export_case_library.py` |
| `Rounds/CaseLibrary.swift` | `legacyCases()` — the old hard-coded array, now only a last-resort fallback |
| `Rounds/GameModels.swift` | MedicalCase, GameSession, PlayerStats SwiftData models |
| `Rounds/DiagnosisRegistry.swift` | Alternative diagnosis name matching via slugs |
| `Rounds/ContentView.swift` | Home screen (Play / Progress / More tabs) |
| `Rounds/GameView.swift` | Core gameplay |
| `Rounds/SubscriptionManager.swift` | RevenueCat singleton |
| `Rounds/RoundsApp.swift` | App entry, seeding, schema migration |

## Critical Nuances

1. **Cases live in Supabase** (`public.cases`, `public.diagnoses`). Edit there, not in Swift. `CaseStore` loads disk cache → bundled JSON → `legacyCases()`. Re-export with `tools/export_case_library.py` only when refreshing the bundled seed.
2. **MedicalCase UUIDs are deterministic** (SHA256 of diagnosis name) — stable across reinstalls, and identical in Supabase. This makes a case's **diagnosis name its permanent identity**: renaming one orphans every `CaseHistoryEntry` pointing at it.
3. **`gameStateRaw` is a String** on GameSession (not an enum) — required for CloudKit compat. Use the `gameState` computed property.
4. **TestFlight + DEBUG builds auto-grant Pro** — no sandbox purchase needed for beta.
5. **Streak freeze** only works if the user missed exactly 1 day (gap of 2 calendar days).
6. **DiagnosisRegistry** (slug-based) is the modern matching system; `alternativeNames` array is legacy fallback.
7. **Schema migration** is manual in `migrateIfNeeded()` — increment the migration key when changing SwiftData models.
8. **Store has a 3-step fallback** at launch: persistent → delete+retry → in-memory.

## Pro Features

- Streak Freeze (1/week, resets Monday)
- Global Leaderboard (school-based rankings)
- **Gates** use `SubscriptionManager.shared.isProUser` (or `ProFeatureGate`): true for Pro *or* when the admin paywall switch `app_config.paywall_enabled` is off, the web's `!shouldGateFeature`. Off opens every gate on both apps at once.
- **Subscriber status** (badges, account rows, streak freezes, invites, restore) uses `hasProAccess()`, which ignores the switch, like the web's `user.hasPro`.
- Free on both apps: the whole Illness Scripts library, debriefs, today's daily. Pro: Case History (with debriefs per past case), past dailies (Case History → Daily), Browse, unlimited Random.

## Deep Links

`rounds://case/{caseID}` — share specific cases with friends (handled in `DeepLinkManager`).
