# Home Energy Coach — Backend API Requirements

**Status:** Draft v0.1 · 25 Nov 2026 (Sprint 3)
**Derived from:** the iOS reference app in `Software/mobile/iOS/HomeEnergyCoach` (every `// TODO:` that waits for a backend), `Software/mobile/AGENTS.md` §8, and the project proposal (FastAPI + PostgreSQL + R/plumber).
**Audience:** back-end owners (FastAPI, PostgreSQL), R analytics owners, iOS/Android client developers.

---

## 1. Scope

The iOS app currently runs entirely on stub data (`StubPlanRecommender`, `StubHomeDashboardProvider`, every `.sample` in `MainAppContent.swift`). Login is skipped, and only the privacy switches are persisted (in `UserDefaults`). This document defines the public REST API the app needs to replace all of those stubs, plus the internal contract between FastAPI and the R service.

### 1.1 Architecture

```
iOS app ──HTTPS/JSON──▶ FastAPI  (/v1, public)  ──▶ PostgreSQL (accounts, WGs, pseudonymous check-ins)
                           │
                           └──HTTP (internal network only)──▶ R analytics service (plumber)
                                                                ├─ k-means user types
                                                                ├─ recommenderlab (habit ranking)
                                                                ├─ arules (next habit / habit pairs)
                                                                ├─ CO₂ intensity forecast (SMARD)
                                                                └─ before/after evaluation
Scheduler (nightly / daily) ──▶ SMARD ingest, R batch scoring, result cache in PostgreSQL
```

**Green-software rule (from the proposal and the in-app "Green software" screen):** R models run in **one nightly batch**, not per request; SMARD data is fetched and cached **once a day**. Public endpoints read precomputed results from PostgreSQL. The only synchronous R call is the first plan after the questionnaire (see §5.3).

---

## 2. General conventions

| Topic | Requirement |
|---|---|
| Base URL | `https://<host>/v1`. Breaking changes → `/v2`. |
| Format | JSON, UTF-8, `snake_case` keys. Enums are lowercase `snake_case` strings (see §4). |
| Time | ISO 8601 with offset (`2026-11-24T12:00:00+01:00`). Dates as `YYYY-MM-DD`. All "day" logic uses **Europe/Berlin** (SMARD is German grid data). |
| Auth | `Authorization: Bearer <access_token>` (JWT, 15 min). Refresh token (30 days, rotating, revocable) stored by the app in the Keychain. |
| Localisation | `Accept-Language: en` or `de`. The server returns codes plus parameters (e.g. `reason_code`), with a server-rendered `text` fallback (§2.2). |
| Errors | RFC 9457 problem JSON (§2.1). |
| Caching | `ETag` + `If-None-Match` on all GETs. `Cache-Control: max-age` on public data (catalogue, green hours). |
| Payload budget | Keep the median response under **5 KB** gzip. The Green Software screen reports network per day, so it is measured. No images in responses; icons are bundled in the app. |
| Idempotency | Writes that can be retried (check-in, quick-win toggle, start habit) are idempotent. `POST` creates accept an optional `Idempotency-Key` header. |
| Contract | FastAPI generates an OpenAPI 3.1 spec. The iOS `Codable` models and Android DTOs are written against it, and CI fails on contract drift. |

### 2.1 Error format

```json
{
  "type": "https://hec.example/errors/validation",
  "title": "Validation failed",
  "status": 422,
  "code": "password_too_short",
  "detail": "Password must have at least 8 characters.",
  "errors": [{ "field": "password", "code": "password_too_short" }]
}
```

Status codes used: `400`, `401` (expired/invalid token → app refreshes once, then signs out), `403`, `404`, `409` (conflict, e.g. email taken), `422`, `429` (rate limit), `503` (R/SMARD data not ready yet; include `Retry-After`).

### 2.2 Localised reasons

Recommendation reasons in the app ("4 of 5 similar users kept it", "You're home Saturdays 12–15", "Pairs with H05") come from models, so they must be structured:

```json
{ "reason_code": "similar_users_kept", "params": { "kept": 4, "of": 5 }, "text": "4 of 5 similar users kept it" }
```

The client localises `reason_code` from its string catalogue and falls back to `text` for unknown codes.

---

## 3. Data placement and privacy

The proposal says *personal data stays on the phone; PostgreSQL holds only shared and pseudonymous data*. The API below follows that rule as far as the screens allow:

| Data | Stored where | Why |
|---|---|---|
| Name, email, password hash | Server | Account and login (A2/A3). |
| Questionnaire answers (O1–O6) | Server, linked to a **pseudonymous user ID** | Needed for k-means and ranking. Postcode is reduced to the first 2 digits (region) before storage. |
| Home-hours grid (O5) | **Phone only** by default | Green-window personalisation is computed on-device (§5.6). Sent to the server only if `improve_recommendations = true`. |
| Check-ins, habit status, quick wins | Server (pseudonymous) | Needed for habit strength, before/after tests and the WG challenge. |
| WG membership, agreement, challenge | Server | Shared by definition. |
| Privacy switches | Phone (current) + server copy | The server needs `share_progress_with_wg` and `improve_recommendations` to enforce them. |
| Location, contacts, microphone | **Never collected** | Shown in the app on screen 09. |

**Hard requirements:**
- `improve_recommendations = false` (the default, GDPR opt-in) → the user's data is **excluded from model training** in the nightly batch. It is still used to compute *their own* plan.
- `share_progress_with_wg = false` → that member's individual contributions are hidden from flatmates and only counted in the WG total.
- `sharesCheckInsAnonymously` (O6) and `improve_recommendations` (09) are the **same consent**. The server stores it once.

---

## 4. Shared enums (must match the Swift enums)

| Field | Values | Swift source |
|---|---|---|
| `flat_size` | `under_50`, `50_to_80`, `80_to_110`, `over_110` | `FlatSize` |
| `hot_water` | `central_boiler`, `electric_instant`, `electric_tank`, `not_sure` | `HotWaterSystem` |
| `shower_duration` | `under_5`, `5_to_10`, `over_10` | `ShowerDuration` |
| `heating` | `gas_central`, `district`, `electric_heaters`, `heat_pump` | `HeatingSystem` |
| `appliance` | `washer`, `dishwasher`, `dryer`, `oven`, `gaming_pc`, `e_scooter`, `fan_heater`, `freezer` | `Appliance` |
| `day_part` | `morning` (6–10), `midday` (10–14), `afternoon` (14–18), `evening` (18–22), `night` (22–6) | `DayPart` |
| `day_type` | `weekdays`, `weekend` | `DayType` |
| `focus` | `cutting_co2`, `saving_money`, `with_my_wg`, `seeing_progress` | `CoachFocus` |
| `nudge_frequency` | `weekly`, `few_times_a_week`, `daily` | `NudgeFrequency` |
| `habit_category` | `timing`, `reduction`, `one_time` | `HabitCategory` |
| `check_in_state` | `none`, `done` (in a green hour), `partial` (done outside a green hour) | `CheckInState` |
| `habit_status` | `next`, `active`, `automatic`, `dismissed` | new (`HabitCatalogueViewModel.Status` + plan actions) |
| `level` | integer `1…3` (impact, effort, fit dots) | `impactLevel`, `strength`, `fit` |

Habit codes are `H01`…`H22` and are stable identifiers across server, R and clients.

---

## 5. Public endpoints

### 5.1 Authentication (A2 Create account, A3 Log in)

Replaces the TODOs in `AppCoordinator.swift` (lines 174, 188) and turns on `LogInViewModel(requiresCredentials: true)`.

| Method | Path | Purpose |
|---|---|---|
| `POST` | `/auth/register` | Create an account |
| `POST` | `/auth/login` | Email + password login |
| `POST` | `/auth/refresh` | Rotate tokens |
| `POST` | `/auth/logout` | Revoke the refresh token |
| `POST` | `/auth/password-reset` | *Deferred.* There is no design yet; the app shows `ComingSoonViewController`. Reserve the path. |

**`POST /auth/register`**
```json
{
  "name": "Lena",
  "email": "lena@example.com",
  "password": "••••••••",
  "invite_code": "SONNE-12",
  "accepts_terms": true,
  "terms_version": "2026-11"
}
```
Rules (the server is the source of truth; the client checks in `AccountValidation.swift` are only hints):
- `name`: 1–50 characters after trimming.
- `email`: valid and unique (case-insensitive). Duplicate → `409 email_taken`.
- `password`: at least 8 characters (`PasswordStrength.minimumLength`). Hash with Argon2id.
- `accepts_terms` must be `true`. Store the consent timestamp and `terms_version`.
- `invite_code` is optional, uppercased and trimmed. If it is valid, join that WG. If it is invalid → `422 invalid_invite_code`, and **no** account is created (so the user can fix the code).

`201` response (the login response has the same shape):
```json
{
  "access_token": "…", "refresh_token": "…", "expires_in": 900,
  "user": { "id": "u_7f3c…", "name": "Lena", "has_profile": false, "wg_id": "wg_91a…" }
}
```
`has_profile` decides navigation: `false` → questionnaire O1; `true` → Home (returning users skip setup, as required by AGENTS.md §8).

**Login security:** rate-limit to 5 failed attempts per email per 15 min (`429`). Return a generic `401 invalid_credentials` that does not reveal whether the email exists.

**Face ID** (`logInViewControllerDidSelectFaceID`): no endpoint. The app keeps the refresh token in the Keychain behind `LocalAuthentication` and calls `/auth/refresh`.

### 5.2 Account and privacy (09 Data & privacy)

| Method | Path | Purpose | Replaces |
|---|---|---|---|
| `GET` | `/me` | User, WG and flags | — |
| `GET` | `/me/settings` | Privacy switches | `UserDefaultsPrivacySettingsStore` (keep as a local cache) |
| `PUT` | `/me/settings` | Update switches | same |
| `GET` | `/me/export` | GDPR Art. 20 export (JSON) | `MainCoordinator.presentExport` TODO |
| `DELETE` | `/me` | GDPR Art. 17 deletion | `MainCoordinator` line 134 TODO |

`PUT /me/settings`
```json
{ "share_progress_with_wg": true, "improve_recommendations": false, "reminders": true }
```

`GET /me/export` returns everything the server holds for the user: account, profile, plan, habit statuses, check-ins, quick wins, WG membership, settings and consent log. The app merges this with its local data and shares one `home-energy-coach-data.json`.

`DELETE /me` → `204`. It deletes or anonymises all personal rows immediately and revokes all tokens, removes the user from their WG (the WG total keeps anonymous counts), and purges the user from backups within 30 days. The app calls this **before** clearing local data and signing out.

### 5.3 Questionnaire and personal plan (O1–O7)

Replaces `StubPlanRecommender` and the TODO in `AppCoordinator.makePlanSetup`.

| Method | Path | Purpose |
|---|---|---|
| `PUT` | `/me/profile` | Save the O1–O6 answers and return the plan (O7) |
| `GET` | `/me/profile` | Read the answers back (for a future "edit profile") |
| `GET` | `/me/plan/summary` | O7 "Your plan" (also used by 08 Impact for the user type) |

**`PUT /me/profile`** (maps 1:1 to `PlanSetupDraft`)
```json
{
  "household_size": 3,
  "flat_size": "50_to_80",
  "postcode": "60311",
  "yearly_kwh": null,
  "hot_water": "central_boiler",
  "shower_duration": "5_to_10",
  "heating": "gas_central",
  "appliances": ["washer", "dishwasher", "oven"],
  "laundry_loads_per_week": 2,
  "dishwasher_runs_per_week": 3,
  "home_slots": [{ "part": "midday", "days": "weekend" }, { "part": "evening", "days": "weekdays" }],
  "washer_has_delay_timer": false,
  "focus_areas": ["cutting_co2", "with_my_wg"],
  "nudge_frequency": "few_times_a_week",
  "shares_check_ins_anonymously": false
}
```
Validation: `household_size` 1–6; `laundry_loads_per_week` and `dishwasher_runs_per_week` 0–14; `postcode` must be a 5-digit German postcode or empty; `yearly_kwh` is optional and must be > 0; the run counts are ignored when the matching appliance is not selected. `home_slots` is optional (see §3) and is used only for the "You're home Saturdays 12–15" style reasons.

**Response `200`** = `PlanSummary`:
```json
{
  "user_type": { "id": 1, "name": "Heating-heavy", "cluster_count": 3, "method": "k-means" },
  "headline": "Your WG is heating-heavy.",
  "explanation": "Heating is about two-thirds of your energy, so your plan starts there.",
  "footprint_kg_per_month": 110,
  "similar_wgs_kg_per_month": 125,
  "first_habits": [
    { "code": "H05", "title": "Lower the thermostat by 1°C", "strength": 3,
      "reason": { "reason_code": "biggest_lever_for_type", "params": { "type": "heating_heavy" }, "text": "Biggest lever for heating-heavy WGs" } },
    { "code": "H01", "title": "Run laundry in green hours", "strength": 2,
      "reason": { "reason_code": "home_during_window", "params": { "day": "sat", "from": 12, "to": 15 }, "text": "You're home Saturdays 12–15" } },
    { "code": "H07", "title": "Stoßlüften instead of a tilted window", "strength": 2,
      "reason": { "reason_code": "similar_users_kept", "params": { "kept": 4, "of": 5 }, "text": "4 of 5 similar users kept it" } }
  ]
}
```
Notes:
- This is the **only synchronous R call** in the API: assign the user to a cluster (precomputed centroids, a fast nearest-centroid lookup) and rank habits. Target p95 under 1.5 s. If R is unavailable, fall back to a rule-based plan using the same schema and mark it with `"fallback": true`. Never block onboarding.
- The proposal targets **five** ranked habits with kWh/CO₂/€ savings, but the design shows three. Return `first_habits` with up to 5 entries plus `savings` (§5.4); the client shows the first 3.

### 5.4 Habit catalogue (05) and Plan tab (02)

| Method | Path | Purpose | Replaces |
|---|---|---|---|
| `GET` | `/habits` | All 22 habits (public, cacheable) | `HabitCatalog.all` (16 hard-coded) |
| `GET` | `/habits/{code}` | One habit | — |
| `GET` | `/me/plan` | Plan tab: next recommendation, alternatives, per-habit status | `PlanTabContent.sample`, `HabitCatalogueViewModel(inPlan:nextCode:)` |
| `POST` | `/me/plan/habits/{code}/start` | "Start habit" | `MainCoordinator.makePlan` TODO |
| `POST` | `/me/plan/habits/{code}/dismiss` | "Not now" | same |

**`GET /habits`** (`Cache-Control: max-age=86400`)
```json
{
  "version": "2026-11-20",
  "habits": [
    {
      "code": "H01", "title": "Run laundry in green hours", "category": "timing", "topic": "laundry",
      "effort": 1, "impact": 2,
      "savings": { "kwh_per_month": 4.0, "co2_kg_per_month": 1.6, "eur_per_month": 1.2 },
      "metric": "loads in green hours",
      "pairs_with": ["H12"]
    }
  ]
}
```
- The **full list of 22** must be served. Today the app shows 16 because H06, H10, H11, H13, H15 and H16 are undefined in the design (AGENTS.md §9). Their content comes from `Home_Energy_Coach_Habit_Catalogue.xlsx`. The client already derives counts ("16 habits", "See all 16") from the list length, so they will update on their own.
- `topic` is `null` for `one_time` habits.

**`GET /me/plan`**
```json
{
  "next": {
    "code": "H07", "title": "Stoßlüften instead of a tilted window",
    "category": "reduction", "topic": "heating",
    "reasons": [ { "reason_code": "type_match", "text": "Your WG is heating-heavy" },
                 { "reason_code": "similar_users_kept", "params": { "kept": 4, "of": 5 }, "text": "4 of 5 similar users kept it" },
                 { "reason_code": "pairs_with", "params": { "code": "H05" }, "text": "Pairs with H05 · thermostat −1°C" } ],
    "impact": 3, "effort": 1, "timing": "Airing times"
  },
  "alternatives": [
    { "code": "H09", "title": "Shorter showers", "detail": "Reduction · hot water", "fit": 2 },
    { "code": "H12", "title": "Wash at 30°C, full loads", "detail": "Pairs with H01", "fit": 1 }
  ],
  "statuses": { "H01": "active", "H05": "active", "H07": "next" }
}
```
- `next` comes from the nightly R ranking (recommenderlab + arules "pairs with"). It may be `null` when every suitable habit is active or dismissed.
- `start` → `200` with the updated `/me/plan` body; the habit becomes `active` and its day counter starts. Idempotent.
- `dismiss` → `200` with the updated body; the next candidate is promoted. A dismissed habit is not suggested again for 14 days.
- Limit: at most **3 active habits** at once (one-at-a-time coaching); a 4th start returns `409 too_many_active_habits`. *Open question — see §9.*

### 5.5 Habit detail and check-ins (03)

Replaces `HabitDetail.sample` (only H01 has data today) and the in-memory `HabitDetailViewModel.checkInToday()`.

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/me/habits/{code}` | Strength, 4-week grid, reminder stages, before/after |
| `PUT` | `/me/habits/{code}/check-ins/{date}` | Check in for a day (idempotent) |
| `DELETE` | `/me/habits/{code}/check-ins/{date}` | Undo (no UI yet; needed for mistakes and sync) |

**`GET /me/habits/H01`**
```json
{
  "code": "H01", "status": "active", "started_on": "2026-11-02",
  "automaticity": 0.35, "day": 23, "typical_days": 66,
  "check_ins": {
    "week_starts": ["2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23"],
    "grid": [["none","none","none","none","none","done","none"],
             ["none","none","none","none","none","done","none"],
             ["none","partial","none","none","none","done","none"],
             ["none","none","none","none","none","done","none"]]
  },
  "reminder_stages": [
    { "frequency_per_week": 3, "period": "weeks_1_2", "is_current": false },
    { "frequency_per_week": 1, "period": "now", "is_current": true },
    { "frequency_per_week": 0, "period": "soon", "is_current": false }
  ],
  "effect": { "before": 0.20, "after": 0.75, "metric": "loads in green hours", "method": "R before/after test", "significant": true }
}
```
- The grid is 4 rows × 7 columns, **Monday first**, oldest row first, and the last row is the current week. This matches the client exactly.
- `automaticity` (0–1) is computed nightly by R from check-in regularity (a Lally-style asymptotic curve). `typical_days` defaults to 66.
- `effect` is `null` until there are at least 2 weeks of data. Before/after is only meaningful for timing habits with a measurable metric.

**`PUT /me/habits/H01/check-ins/2026-11-24`**
```json
{ "occurred_at": "2026-11-24T12:20:00+01:00" }
```
→ `200 { "state": "done", "co2_saved_kg": 0.4, "streak": 3 }`
- The server sets `state`: `done` if `occurred_at` falls inside that day's green window, `partial` otherwise. Non-timing habits are always `done`.
- Only today and the previous 2 days may be checked in (`422 check_in_out_of_range`). The design always returns to Home after a check-in, so the response is kept small.
- The response feeds the Home dashboard and the WG challenge counter right away. It does not wait for the nightly batch.
- **Offline:** the app queues check-ins locally and replays them with `PUT`. The idempotent `PUT` makes this safe.

### 5.6 Green Hours (04, Home card)

Replaces `GreenHoursForecast.sample` and the green-window part of `HomeDashboard`.

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/grid/intensity?date=YYYY-MM-DD` | Public hourly CO₂ intensity (actual and/or forecast) |
| `GET` | `/me/green-hours?date=YYYY-MM-DD` | Personal window + timing suggestions |

**`GET /grid/intensity?date=2026-11-24`** (public, no auth needed, `Cache-Control` until the next SMARD refresh)
```json
{
  "date": "2026-11-24", "timezone": "Europe/Berlin", "kind": "forecast",
  "source": "SMARD", "generated_at": "2026-11-23T18:05:00+01:00",
  "grams_per_kwh": [379,369,359,355,352,359,379,400,359,300,252,210,190,179,190,221,269,331,300,252,241,259,321,352]
}
```
- Always exactly **24 values** (index = local hour 00–23). Daylight-saving days still return 24 values (the extra or missing hour is merged or interpolated), because the client indexes by hour.
- `kind`: `actual` for past days, `forecast` for tomorrow, `mixed` for today.
- Tomorrow's forecast must be available by **18:00** daily. The app shows "Tomorrow · SMARD forecast" and the proposal promises an evening forecast with an alert 30 min before the window. Before it is available → `503` with `Retry-After`.
- Colour thresholds (`clean ≤ 260`, `high ≥ 345` g/kWh) stay on the client (`GreenHoursViewModel`).

**`GET /me/green-hours?date=2026-11-24`**
```json
{
  "date": "2026-11-24",
  "window": { "start_hour": 12, "end_hour": 15, "mean_grams_per_kwh": 186 },
  "suggestions": [
    { "code": "H01", "title": "Laundry", "detail": "Saturday, you're home", "time": "12:00" },
    { "code": "H02", "title": "Dishwasher", "detail": "Set the delay timer tonight", "time": "13:00" }
  ]
}
```
- The window is the cleanest **3-hour** block, limited to the user's home hours. Because home hours stay on the phone by default (§3), the **reference implementation computes the window on the device** from `/grid/intensity` plus the local `home_slots`. This endpoint is only required when the user has shared their home hours. It returns `window: null` if the server does not know them.
- `suggestions` only include *active* timing habits (category `timing`) and appliances the user owns.
- **Push:** a "window opens in 30 min" alert. Preferred: a local notification scheduled by the app (no server push, which is greener and more private). Server-side APNs is out of scope for v1.

### 5.7 Home dashboard (01)

Replaces `StubHomeDashboardProvider`.

**`GET /me/dashboard`**
```json
{
  "user_name": "Lena",
  "wg_name": "Sonnenhof",
  "weekly_change_kg": -4.1,
  "improvement_vs_last_week": 0.18,
  "daily_kg": [1.8, 3.1, 2.2, 4.0, 2.6, 4.4, 1.3],
  "green_window": { "ends_at": "15:00", "habit_code": "H01", "habit_short_name": "laundry" },
  "habit_in_progress": { "code": "H01", "title": "Run laundry in green hours", "day": 23, "automaticity": 0.35, "typical_days": 66 },
  "next_habit": { "code": "H07", "short_name": "Stoßlüften", "reason": { "reason_code": "similar_users_kept", "params": { "kept": 4, "of": 5 }, "text": "4 of 5 similar users kept it" } }
}
```
- `daily_kg`: 7 values for the current week, Monday first. Future days are `null`, not 0.
- `weekly_change_kg` is negative when CO₂ was saved; `improvement_vs_last_week` is a fraction (0.18 = +18 %).
- `wg_name`, `green_window`, `habit_in_progress` and `next_habit` are each nullable. The client hides the matching card when one is `null`.
- One call should be enough to render Home. Target p95 under 300 ms (it reads precomputed rows only).

### 5.8 Quick wins (06)

Replaces `QuickWin.sample` and the in-memory `QuickWinsViewModel.toggle`.

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/me/quick-wins` | All `one_time` habits with done state |
| `PUT` | `/me/quick-wins/{code}` | `{ "done": true }` or `{ "done": false }` |

```json
{
  "done_count": 2, "total": 6,
  "items": [
    { "code": "H21", "title": "Choose a green electricity tariff", "detail": "One decision, big impact", "done": false, "badge": "biggest_impact" },
    { "code": "H22", "title": "Agree on a WG energy agreement", "detail": "Makes habits shared", "done": false, "opens_wg": true },
    { "code": "H17", "title": "Swap remaining bulbs for LEDs", "done": true, "done_at": "2026-10-28", "done_week": 1 }
  ]
}
```
- `done_week` lets the client render "Done in week 1" (week relative to plan start); `done_at` today → "Done today".
- H22 is `done` automatically when every WG member has signed the agreement (§5.9). `PUT` on H22 → `409 managed_by_wg`.
- `done_count` / `total` also feed the "x/6 one-time actions" tile on 08 Impact.

### 5.9 WG: group, challenge and agreement (07)

Replaces `WGOverview.sample`. The invite code is collected at sign-up (A2).

| Method | Path | Purpose |
|---|---|---|
| `POST` | `/wgs` | Create a WG `{ "name": "Sonnenhof" }` → returns `invite_code` |
| `POST` | `/wgs/join` | `{ "invite_code": "SONNE-12" }` |
| `GET` | `/wgs/current` | WG overview (screen 07) |
| `POST` | `/wgs/current/leave` | Leave the WG |
| `POST` | `/wgs/current/invite-code/rotate` | New code (any member) |
| `PUT` | `/wgs/current/agreement` | Set the rules; this resets all signatures |
| `POST` | `/wgs/current/agreement/sign` | Sign the agreement |

**`GET /wgs/current`**
```json
{
  "id": "wg_91a…", "name": "Sonnenhof", "invite_code": "SONNE-12",
  "members": [
    { "id": "u_1", "name": "Jonas", "avatar_color": "green_soft", "is_me": false },
    { "id": "u_2", "name": "Lena",  "avatar_color": "lime",       "is_me": true },
    { "id": "u_3", "name": "Mia",   "avatar_color": "card",       "is_me": false }
  ],
  "challenge": {
    "month": "2026-11", "ends_on": "2026-11-30", "days_left": 7,
    "habit_code": "H01", "title": "30 laundry loads in green hours", "goal": 30,
    "total": 14,
    "contributions": [ { "member_id": "u_1", "count": 7 }, { "member_id": "u_2", "count": 6 }, { "member_id": "u_3", "count": 1 } ]
  },
  "agreement": {
    "code": "H22",
    "rules": [ { "text": "Doors closed between heated and unheated rooms", "habit_code": "H08" },
               { "text": "20°C in shared rooms", "habit_code": "H05" },
               { "text": "Laundry only in green hours", "habit_code": "H01" } ],
    "signed_by": ["u_1", "u_2"]
  }
}
```
- `404 no_wg` when the user has no WG. The client then shows a create/join state (needs a design, see §9).
- Members with `share_progress_with_wg = false` are **omitted** from `contributions`, but their count is still included in `total`.
- Invite codes: format `WORD-NN`, case-insensitive, unique among active WGs. A WG has at most 10 members.
- Challenge: one per WG per calendar month, created by the scheduler on the 1st from the WG's most common active timing habit. `count` is incremented by `done` check-ins of `habit_code`.
- `avatar_color` is assigned by the server in join order from `green_soft`, `lime`, `card` (then repeating).

### 5.10 Impact (08)

Replaces `ImpactSummary.sample`.

**`GET /me/impact`**
```json
{
  "weeks": 6,
  "co2_saved_kg": 18,
  "automatic_habits": 1,
  "habits_in_progress": 3,
  "quick_wins": { "done": 2, "total": 6 },
  "comparisons": [
    { "habit_code": "H01", "title": "Laundry in green hours", "before": 0.20, "after": 0.75, "unit": "share" },
    { "habit_code": "H05", "title": "Thermostat set point", "before": 21.5, "after": 20.5, "unit": "celsius" }
  ],
  "user_type": { "name": "Heating-heavy", "cluster_count": 3, "method": "k-means" }
}
```
- The client renders bars only when `unit == "share"` and text ("21.5 → 20.5 °C") otherwise.
- A habit counts as *automatic* when `automaticity ≥ 0.8` (threshold owned by R and documented in the R service).

### 5.11 Green software (10)

Replaces `GreenSoftwareReport.sample` ("placeholders until we measure the first prototype").

**`GET /meta/green-software`** (public, cacheable for 1 day)
```json
{
  "sprints": [ { "name": "Sprint 3", "wh_per_user_day": 1.5 }, { "name": "Sprint 4", "wh_per_user_day": 1.1 } ],
  "metrics": [
    { "icon": "cpu",   "title": "CPU per session",      "value": 1.2, "unit": "s",  "change": -0.38 },
    { "icon": "cloud", "title": "Network per day",      "value": 48,  "unit": "KB", "change": -0.71 },
    { "icon": "zap",   "title": "Server work per user", "value": 0.3, "unit": "s",  "change": -0.90 }
  ],
  "changes": ["R models run in one nightly batch, not per request", "SMARD data cached once a day", "Small payloads, no autoplay media"]
}
```
The back-end must **measure** these values: request CPU time and response bytes per user per day via middleware, aggregated nightly. The Green Software team (Uddin, Alam) maintains `changes` by hand.

### 5.12 Operations

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/health` | Liveness (no DB) |
| `GET` | `/ready` | DB, R service reachable, SMARD data age < 26 h |
| `GET` | `/meta/app-config` | Minimum supported app version, feature flags (e.g. `login_required`) |

---

## 6. Internal R analytics API (plumber, not exposed publicly)

FastAPI is the only caller. The R service sits on an internal Docker network. All batch outputs are written to PostgreSQL tables, which FastAPI reads.

| Method | Path | Used by | Model |
|---|---|---|---|
| `POST` | `/cluster/assign` | `PUT /me/profile` (sync) | k-means: nearest centroid → `user_type` |
| `POST` | `/recommend/initial` | `PUT /me/profile` (sync) | Rule filter + item-based CF → top-5 habits with reasons |
| `POST` | `/batch/nightly` | Scheduler 02:00 | Re-fit/score: k-means, recommenderlab ranking, arules next habit, automaticity, before/after tests, impact aggregates |
| `POST` | `/forecast/intensity` | Scheduler after SMARD ingest (~17:30) | Regression → 24 h CO₂ intensity for tomorrow |
| `GET` | `/health` | `/ready` | — |

Requirements:
- The **training set excludes** users with `improve_recommendations = false` (§3). Before real users exist, the synthetic users from the cold-start plan are used.
- Every output row stores `model_version` and `computed_at`, so the evaluation (Precision@5 vs the popularity baseline, a ≥ 70 % window-overlap back-test) can be reproduced.
- The sync endpoints must answer in under 1 s and must not re-train.
- Tests: `testthat` for every endpoint, and contract tests from FastAPI (`pytest`) against a running plumber container in CI.

### 6.1 Scheduled jobs

| Time (Europe/Berlin) | Job |
|---|---|
| 17:30 daily | Ingest SMARD (generation per source, day-ahead forecast) → compute intensity → `/forecast/intensity` → cache tomorrow by 18:00 |
| 02:00 daily | `/batch/nightly` |
| 1st of month 00:05 | Close last month's WG challenges, open new ones |
| 03:00 daily | Purge deleted accounts and expired refresh tokens; aggregate green-software metrics |

---

## 7. Minimal PostgreSQL schema (guide, not binding)

`users` (id, name, email, password_hash, created_at, terms_version, consent_at, deleted_at) · `refresh_tokens` · `settings` (user_id, share_progress_with_wg, improve_recommendations, reminders) · `profiles` (user_id, answers jsonb, postcode_region, updated_at) · `habits` (code, category, topic, effort, impact, savings…, version) · `user_habits` (user_id, code, status, started_on, dismissed_until, automaticity) · `check_ins` (user_id, code, date, occurred_at, state) — unique (user_id, code, date) · `quick_wins` (user_id, code, done_at) · `wgs` (id, name, invite_code) · `wg_members` (wg_id, user_id, joined_at, avatar_color) · `wg_agreements` / `wg_agreement_signatures` · `wg_challenges` · `grid_intensity` (date, hour, grams, kind, source, generated_at) · `model_outputs_*` (user_type, rankings, impact, with model_version) · `api_metrics`.

---

## 8. Screen → endpoint → code to replace

| Screen | Endpoint(s) | iOS code to replace |
|---|---|---|
| A2 Create account | `POST /auth/register` | `AppCoordinator` `createAccountViewController(_:didSubmit:)` |
| A3 Log in | `POST /auth/login`, `/auth/refresh` | `AppCoordinator` `logInViewController…`; `LogInViewModel.requiresCredentials` |
| O1–O7 | `PUT /me/profile` | `StubPlanRecommender`; `makePlanSetup` `onFinish` |
| 01 Home | `GET /me/dashboard` (+ `/grid/intensity`) | `StubHomeDashboardProvider` |
| 02 Plan | `GET /me/plan`, `POST …/start`, `POST …/dismiss` | `PlanTabContent.sample`; `MainCoordinator.makePlan` |
| 03 Habit | `GET /me/habits/{code}`, `PUT …/check-ins/{date}` | `HabitDetail.sample`; `makeHabitDetail` |
| 04 Green Hours | `GET /grid/intensity`, `GET /me/green-hours` | `GreenHoursForecast.sample` |
| 05 Catalogue | `GET /habits`, `GET /me/plan` (`statuses`) | `HabitCatalog.all`; `HabitCatalogueViewModel` defaults |
| 06 Quick wins | `GET/PUT /me/quick-wins` | `QuickWin.sample`; `QuickWinsViewModel.toggle` |
| 07 WG | `/wgs/*` | `WGOverview.sample` |
| 08 Impact | `GET /me/impact` | `ImpactSummary.sample` |
| 09 Data & privacy | `/me/settings`, `GET /me/export`, `DELETE /me` | `UserDefaultsPrivacySettingsStore`; `presentExport`; `onDeleteAccount` |
| 10 Green software | `GET /meta/green-software` | `GreenSoftwareReport.sample` |

Client-side work implied by this spec: an `APIClient` behind the existing `…Providing` / `…Recommending` protocols (so the stubs remain test doubles), Keychain token storage, an offline check-in queue, and local notifications for green windows.

---

## 9. Open questions for the team

1. **Per-member WG contributions vs privacy.** Screen 07 shows each flatmate's count (7 / 6 / 1), but the proposal says the challenge "never shows who did what". The current draft shows individual counts only for members who opt in with `share_progress_with_wg`. Does the team agree?
2. **Where personal data lives.** The proposal keeps personal data on the phone (SwiftData), but plan, check-ins and impact need server-side R. This draft stores them **pseudonymously** on the server and keeps the home-hours grid on the device. Does that need sign-off from the supervisor?
3. **Number of habits in the plan.** The proposal says 5 ranked habits; the design shows 3 on O7. Is there a cap on simultaneously active habits (proposed: 3)?
4. **No-WG state and creating a WG.** There is no design for "create a WG" or "join later" outside sign-up. One is needed before `/wgs` can be used fully.
5. **Password reset.** Is it email link or code? There is no design yet; only the path is reserved.
6. **Meter readings.** The proposal mentions optional manual meter readings as a refinement (`yearly_kwh` exists in O1). Should there be a recurring reading endpoint?
7. **Server push.** Is a local notification for green windows enough for the pilot, or does the team want APNs?
