# Rounds Hospital on iPhone: assessment and plan

**Question (owner):** can Rounds Hospital, the web game in beta, come to the iOS app, labelled as beta?

**Answer:** yes, and cheaply, if the iPhone shows the web game itself inside native chrome (a `WKWebView`) rather than rebuilding it. That needs one small web route to sign the player in. Any version where the rules run on the phone is a different and much bigger project, and it would undo how the game protects its answers.

Measured on rounds-web `main` at `62bc2aa` (14 Dec 2026).

## 1. What the web game is

| | |
|---|---|
| Rules core | `lib/hospital/*`: 33 files, **7,246 lines** (engine 904, catalog 1,308, types 552, problems 494, view 482, autoplay 527, review 406, care 363 …), plus **27 disease files, 5,576 lines**. About 12,800 lines of rules and content, held to its own lint (`npm run lint:sim`) and an automated player (`scripts/hospital-*.test.ts`, 1,751 lines). |
| Interface | `components/hospital/*`: **13,438 lines**, of which **8,469 are the Three.js 3D clinic and city** (`ClinicScene` 3,082, `CityScene` 1,431). Already laid out for phones: panels become bottom sheets under the `md` breakpoint. |
| Where the engine runs | **Only on the server.** `app/hospital/actions.ts` (Next.js server actions) loads the row, runs `applyAction`, saves with an optimistic `version` check, and returns a redacted `ClientHospital` (`lib/hospital/view.ts`). The browser never sees disease ids, severity or unearned results. |
| Server surface | 8 server actions: `loadMyHospital`, `createHospital(name)`, `hospitalAction(action)` (18 action types: history, exam, order, treat, code the diagnosis, problems, discharge, end day, buy, place, customize …), `loadCity`, `loadNewspaper`, `loadWard`, `loadProfile`, `reportIssue`, plus `practiceLesson`. |
| Storage | `sim_hospitals` (one row per player, `state` jsonb, public columns for the city and newspaper; **service role only**: `revoke all … from anon, authenticated`). Also `sim_case_outcomes`, `sim_content` (admin-written cases overriding the built-ins, loaded every 30 s), `sim_settings`, `sim_case_checks`, and `missed_items` (source `hospital`, which already feeds Weak Spots on both apps). **No RPCs**: every write is the service role inside the Next.js server. |
| Who can play | Not an `app_config` switch. `sim_settings.access` (`everyone` / `team` / `off`) read by `canPlayHospital` (`lib/hospital/gate.ts`): signed-in players with an email. Anonymous sessions are refused (`isAnonymous = !email`). |
| Pages | `/hospital` (game, or the public beta page), `/app/hospital` (intro and status), `/admin/hospital-sim` (cases, checks, hospitals). |
| How fast it changes | All 33 commits to `lib/hospital` (squash-merged PRs) landed between 1 and 7 Dec; with the interface, +33,310 / −7,050 lines. Nothing in the last 7 days. A young game that moves in bursts. |

## 2. The options

| | Cost to beta | Drift risk | App Store risk | Player experience |
|---|---|---|---|---|
| **(a) Native SwiftUI port of the rules** | 10–14 weeks (12.8k lines of rules and content, the lint-grade invariants, the automated player, a 3D scene in SceneKit) | **Very high.** Two copies of rules that changed 33 times in a week, and admin cases in `sim_content` that would have to run identically in Swift | Low | Best feel, but only once it catches up, and it would lag every web change |
| **(b) Native SwiftUI over the server engine** | 5–8 weeks for 2D panels (chart, orders, inbox, build, newspaper); more for 3D | Low for rules (one engine). **Medium–high for the interface**: `ClientHospital` (types.ts) and 18 actions mirrored as Codable, and every new panel built twice | Low | Native panels; the 3D clinic dropped or rebuilt |
| **(c) The web game in a `WKWebView`, native chrome** | **~1 week** | **None for rules or interface**: the same page | Low–moderate (below) | The real game, 3D included, same hospital on both apps; feels like a web page in places (no native gestures or haptics) |
| **(d) Native shell + JavaScriptCore copy of the engine** | 4–6 weeks plus a native interface | Medium: a build step syncing the bundle | Moderate (downloaded script) | Offline play the game doesn't need |

**Why (a) and (d) are wrong here, not just expensive.** The engine needs the *unredacted* state: every patient's real diagnosis. Running it on the phone puts the answers on the device. The server would then have to accept a state the phone computed, which breaks the city and the newspaper rankings (richest, best outcomes, best value) and lets anyone edit their hospital. `sim_hospitals` is deliberately service-role only. Offline play adds nothing: the game is turn-based, and nothing happens while you're away.

**Why not (b) first.** Server routes are easy: wrap the same functions in `app/api/hospital/*` that take a bearer token, and the rules can't drift. The cost and the drift are in the 13k-line interface, which is most of the game's charm (the 3D clinic) and is still changing. Building it twice before we know iPhone players want it is the wrong order.

### Recommendation: (c) now, (b) later only if the beta earns it

Ship the web game in a native shell as a beta, behind `enable_ios_hospital`. Measure. If iPhone players stay and the friction is the web feel, move the 2D panels to native over bearer-token API routes (b), keeping the 3D view as web.

## 3. How (c) works

**Native chrome** (`Rounds/HospitalBeta.swift`): a slim top bar with close, "Rounds Hospital" and a **BETA** pill, and a menu (Reload, Open on the web). A one-time beta note ("Things will change, and some may break. One hospital per account. Report a problem is in the game's menu"). Loading, offline and not-ready states.

**Sign-in handover** (the one server change: rounds-web `app/api/hospital/app-session/route.ts`, in [roundsapp-landing#374](https://github.com/thisisalimirza/roundsapp-landing/pull/374), with its checks in `lib/hospital/app-session.ts` and the `enable_ios_hospital` card in Admin → Switches):

1. The app refreshes its Supabase session and opens `GET /api/hospital/app-session?next=/hospital` with `Authorization: Bearer <access token>`. It goes in a header, never the URL, so it stays out of history, logs and referrers.
2. The server verifies the token with the auth server, refuses tokens older than 5 minutes and accounts without an email, and refuses if the admin has closed the game.
3. If the web view's cookie is already this player's session, it just redirects. Otherwise it mints a one-time magic-link token server-side (`auth.admin.generateLink`, which sends no email) and verifies it on a cookie client, as `app/auth/confirm/route.ts` already does. The new cookies ride on the 303 to `/hospital`.
4. Why a *separate* web session: copying the app's tokens into cookies would put one refresh token in two clients. With refresh-token rotation, whichever refreshes first can revoke the other and sign the player out of the app.

**Navigation rule** (`HospitalRoute.decide`): the web view stays inside `/hospital`. "Exit to Rounds" (`/app`) closes the screen. A bounce to `/signin` shows "couldn't sign you in". Any other link opens in Safari.

**Cookies** live in the hospital's own `WKWebsiteDataStore(forIdentifier:)`, so `HospitalBeta.forget()` can wipe them on sign-out without touching anything else.

**User agent** gains `RoundsiOS/<version>`, so PostHog can split iPhone players in the events the page already sends (`hospital_opened`, `hospital_action`, `hospital_day_ended`, `hospital_stay_finished` …). The web can also use it to adapt the page later.

**Who can play:** players without an email see "Rounds Hospital needs an account" and the existing sign-in sheet (`SecureAccountPromptView`).

### App Store notes

- **Guideline 4.2 (minimum functionality / "just a website"):** not at issue. It's one mode inside a native app.
- **2.5.2 (code that changes the app):** web content shown through WebKit is the accepted exception.
- **3.1.1 (payments):** the hospital page has **no** Pro, pricing or Stripe links (checked: its only link out is `/app`). Hospital money is game money. Keep it that way, or hide any upsell when the user agent says `RoundsiOS`.
- **2.2 ("betas belong in TestFlight"):** applies to whole apps. A feature marked Beta inside a finished app is common, but some reviewers read it strictly. If one objects, relabel it "Early access" with one string change.
- The App Review notes should say it needs an email account and include the demo account.

## 4. Phases

| Phase | What | Effort | Needs from the owner |
|---|---|---|---|
| **0: proof (this PR)** | `HospitalBeta.swift` (shell, beta note, states, navigation rule, handover request), a Game Modes card behind `enable_ios_hospital` (default off, DEBUG on), this plan, the proposed route. DEBUG can load the web repo's local preview harness (`/e2e/hospital?screen=…`) to work on the shell with no account and no writes. | done (~1 day) | — |
| **1: beta** | ~~Write the web route with tests and register the switch in Admin → Switches~~: done in [roundsapp-landing#374](https://github.com/thisisalimirza/roundsapp-landing/pull/374) (merge it, then try the hand-over on its Vercel preview with a test account). On the phone: wipe `HospitalBeta.forget()` on sign-out and account switch (`AccountManager`), test on a real device (WebGL memory on an older iPhone, audio, rotation, keyboard on the name field), and send the web a hint to hide its own "Exit to Rounds" in favour of the native close. TestFlight, then turn the switch on. | **2–3 days** (iOS; the web part is written) | Merge #374; the switch flip |
| **2: feels native** | A home/Play card with the hospital's status (beds, cash, grade, unread mail) from a small bearer-token read route (the web's `loadHospitalStatus`). A tiny JS bridge (`window.webkit.messageHandlers.rounds`) for haptics at End day and for "close". The study cards the web already writes to `missed_items` show up in Weak Spots on iPhone with no extra work (source `hospital`). | **3–5 days** | — |
| **3: full (only if the beta earns it)** | Native SwiftUI panels (chart, orders, discharge, inbox, newspaper) over bearer-token API routes that call the same `applyAction`, `clientHospital` and `loadNewspaper` (option b), with the 3D clinic kept as an embedded web view or rebuilt in RealityKit. A shared JSON contract for `ClientHospital` and `HospitalAction`, generated from the zod/TS types so it can't drift silently. | **5–8 weeks** (2D), +3–4 weeks (3D) | A decision from beta numbers: iPhone sessions per week and day-7 return vs the web |

**What "full" means:** the same hospital on both apps (already true from phase 1), played natively where it matters most on a phone (the chart and orders), with rules that still exist only once, on the server.

## 5. Risks to watch in the beta

- **Memory.** The 3D clinic is heavy. iOS kills a web content process under pressure, and the shell reloads (`webViewWebContentProcessDidTerminate`), but test on the oldest supported phone.
- **Two tabs, one hospital.** The web already handles this (optimistic `version`, "changed in another tab"), so phone and laptop at once is safe.
- **Session lifetime.** The web view's session refreshes itself like any browser's. Each open re-checks the app's account, so a changed account replaces it.
- **No offline.** By design. The shell says so and offers Try again.

## 6. Decision

**Approved (14 Dec 2026):** the WebView approach and its one web change. The route is in [roundsapp-landing#374](https://github.com/thisisalimirza/roundsapp-landing/pull/374), not merged. Nothing reaches players until both PRs are merged, 1.7 ships, and **Admin → Switches → Rounds Hospital (beta)** is turned on.
