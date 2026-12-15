# Rounds platform contract (iOS ⇄ web)

Rounds is one product on two apps. **Supabase decides; the apps display.**
RevenueCat decides Pro. PostHog only observes. This file lists the server
entry points both apps share, and the rules for adding new ones, so a feature
built on the web can be brought to the iPhone by calling the same function.

## The rules

1. **Writes go through the server function the web uses.** Never insert into a
   shared table from iOS when the web goes through an RPC: the RPC carries the
   rules (streaks, duplicates, clamps, Weak Spots). If the web writes with the
   service role (no RPC exists), add a `security definer` RPC for both apps
   rather than opening the table.
2. **One meaning per field.** Same names, same units, same day rule. A "day"
   is the player's local calendar day as `YYYY-MM-DD` (`LocalDay.key()`),
   except Rapid Fire's ranked day, which is the server's Eastern date.
3. **Content lives on the server.** Bundled JSON/Swift data is only an offline
   fallback and first-launch seed, replaced by the server copy when it loads.
4. **New features ship behind a switch.** Add an `enable_<feature>` row to
   `app_config`, read it through `ServerConfig.shared`, and both apps can turn
   it on (or off) together without an App Store update.
5. **Idempotent by client id.** Every write carries a client-generated UUID so
   a retry, an offline queue, or two devices can never double-count.
6. **Don't recompute on the phone what the server returns.** Show the server's
   streak, score and totals where it gives them; local values are a cache.
7. **Generous by default.** When the apps disagree, resolve toward the player
   (keep the higher streak, keep Pro, keep the play).

## Shared server entry points

| What | Server | iOS caller | Web caller |
|---|---|---|---|
| Finish a case | `record_case_play` | `CasePlayRecorder` (queued, retried) | `app/app/play/actions.ts` |
| Counters from older builds / backfill | `sync_progress` | `ProgressSyncManager` (skipped while a case is queued) | — |
| Finish a Rapid Fire run | `record_rapid_fire_run_v2` | `RapidFireGame` | `app/app/play/rapid/actions.ts` |
| Side-mode content (Connections, DDx) | `get_game_content(mode, day)` | `GameContentStore` | `lib/game/modes-store.ts` (service role) |
| Finish a Connections / DDx puzzle | `record_game_play` | `GameContentStore.recordConnections` | `lib/game/modes-play.ts` (service role) |
| Leaderboards | `web_leaderboard`, `set_web_display_name`, `set_web_school` | `LeaderboardService` | leaderboard page (same RPCs) |
| Settings and switches | `app_config` (read) | `ServerConfig` | `lib/config/app-config.ts` |
| Announcements | `get_ios_announcement` + `player_announcement_events` | `AnnouncementCenter` | `get_active_announcements` |
| What's New (behind `enable_ios_remote_whats_new`, off) | `changelog_entries` (select, published rows; every version after the last one seen, up to the app's own) | `RemoteChangelog` / `WhatsNewManager` (disk copy, then compiled `AppChangelog`, which also wins when it is for a newer version than the server's) | `app/whats-new/page.tsx`; written in Admin → What's New |
| Account merge | `claim_anonymous_account` | `AccountManager` | `lib/auth/claim-guest.ts` |
| Pro | RevenueCat (`rc-mirror` mirrors to Supabase) | `SubscriptionManager` | `lib/pro` |
| Target exam, exam date, goal, show in activity | `profiles.target_exam` (step1/step2ck), `exam_date`, `target_epc` (Step 1 goal: NBME EPC 1–100, since Step 1 is pass/fail), `target_score` (Step 2 CK goal, 1–300), `show_in_activity` (own row, column grants) | `StudyProfileStore.saveExamPlan` | `app/app/profile/actions.ts` |
| School | `set_web_school` (read back from `leaderboard_entries`) | `AccountManager.saveProfileDetails`, `LeaderboardService.setSchool` | `app/app/profile/actions.ts` |
| Count me in my class report | `set_cohort_reporting(p_on)` | `StudyProfileStore.setCountedInClass` | `app/app/settings/actions.ts` |
| Daily goal ring (3 a day; on iOS the player can pick 1, 3, 5 or 10, kept on the device since the web has no column for it) | today's `case_history` rows | `StudyProfileStore` / `StreakStudyLine`, `DailyGoalPill` (Play tab) | `components/app/GoalRing.tsx` |
| Faculty assignments (an unplayed case shows as "Assigned case N", never its diagnosis; only plays after the assignment was set count) | `my_faculty_assignments()` | `StudyProfileStore` / `AssignmentsView`, `AssignmentsHomeRow` | `components/app/Assignments.tsx` |
| Training Ground reviews (behind `enable_training_ground`) | `case_reviews` (owner insert/select under RLS; client UUID, insert-only) + FSRS replayed on each app | `TrainingReviewLog` / `TrainingGroundScheduler` | `lib/learning/training-ground.ts` |
| Practice exam tracker and real exam results (research; `enable_exam_results`, off) | `save_practice_exam` / `delete_practice_exam` → `practice_exams` (client id; each form keeps only the number its report gives); `save_exam_result(p_exam, p_status, p_score, p_exam_date)` → `planner_exams` (Step 1 pass/fail; Step 2 CK score, pass or fail by the passing score on its exam date); read both (own rows, `deleted_at is null`); offer/ask memory in `profiles.nudges.examResults` (local days, read-modify-write keeping other keys). Pass estimate computed on the device, same vectors as the web (`estimateVersion` 1) | `ExamResultsStore` / `ExamResultsHomeCard` (Play tab), `PracticeExamsView` (More tab, Settings → Study) | `lib/exam-results/rules.ts`, `actions.ts`, `components/app/ExamResults.tsx` |
| Rounds Hospital (beta; `enable_ios_hospital`, off) | The web game itself (`/hospital`, server actions over `sim_hospitals`, service role); the phone runs no rules. Sign-in handover `GET /api/hospital/app-session` with a bearer token (rounds-web `app/api/hospital/app-session/route.ts`, in roundsapp-landing PR #374, not merged yet). Plan: `docs/HOSPITAL_IOS_PLAN.md` | `HospitalBetaView` (web view in native chrome; entry in Game Modes) | `app/hospital/*`, `components/hospital/*`, `app/api/hospital/app-session` |

Contract details for settings and announcements: `rounds-web/docs/server-driven.md`.

## Bringing a web feature to iOS (checklist)

1. Find the web feature's server calls. If it writes with the service role,
   add an RPC first (rule 1) and test it on a throwaway local Postgres.
2. Add the `enable_<feature>` switch (rule 4), off in production.
3. Port the rules exactly (scoring, seeding, matching). The web code wins any
   disagreement.
4. Build the UI in the iOS style (rounded type, blue→purple, `GatePrimaryButton`).
5. Add a row to the table above.
