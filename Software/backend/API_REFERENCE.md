# Home Energy Coach — Backend API Reference

**Version:** 0.1.0 · 6 Dec 2026 · implementation in `Software/backend` (FastAPI)
**Specification:** [`API_REQUIREMENTS.md`](API_REQUIREMENTS.md) (what the API must do) · this file (what the implementation does)
**Machine-readable contract:** [`openapi.json`](openapi.json) (OpenAPI 3.1, exported from the code) · live at `/docs` and `/openapi.json` on a running server
**Setup and running:** [`README.md`](README.md)

All examples below were produced by the real code with a test R service, so field names and shapes are exact. Long IDs and tokens are shortened with `…`.

## How to run

Set up the Neon database once and put the `app_api` connection string in `config.ini` first (see [`README.md`](README.md#run)).

```bash
cd your folder path
git checkout dev_mazba
cd Software/backend
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
cp config.example.ini config.ini   # then fill in [database] and [security]
uvicorn app.main:app --reload
```

Then open http://localhost:8000/docs

---

## Contents

1. [Conventions](#1-conventions)
2. [Authentication](#2-authentication)
3. [Errors](#3-errors)
4. [Endpoint overview](#4-endpoint-overview)
5. [Endpoints in detail](#5-endpoints-in-detail)
6. [How the API uses the R analytics service](#6-how-the-api-uses-the-r-analytics-service)
7. [Internal job endpoints](#7-internal-job-endpoints)
8. [Storage](#8-storage)
9. [Differences from API_REQUIREMENTS.md](#9-differences-from-api_requirementsmd)

---

## 1. Conventions

| Topic | Behaviour |
|---|---|
| Base URL | `http://localhost:8000/v1` locally. All public paths below are relative to `/v1`. |
| Format | JSON, UTF-8, `snake_case` keys. Enums are lowercase strings (section 4 of the requirements). |
| Dates and times | Dates are `YYYY-MM-DD`. Times are ISO 8601 with an offset. "Today", weeks and hours use **Europe/Berlin**. Weeks start on Monday. |
| Habit codes | `H01`…`H22`, the same codes as the iOS app. Path parameters must match `H` + two digits. |
| Caching | Every successful `GET` gets an `ETag`. Sending it back in `If-None-Match` returns `304 Not Modified` with no body. `/habits` and `/meta/green-software` send `Cache-Control: public, max-age=86400`; `/grid/intensity` sends `max-age=3600`. |
| Idempotency | Check-ins and quick wins use `PUT`, so they can be retried safely. `start` on an already active habit changes nothing. |
| Nullable fields | Fields that depend on R models that do not exist yet are returned as `null` (see [section 9](#9-differences-from-api_requirementsmd)). Clients should hide the matching UI. |

---

## 2. Authentication

1. `POST /auth/register` or `POST /auth/login` returns an **access token** (JWT, valid 15 minutes) and a **refresh token** (valid 30 days).
2. Send the access token on every `/me/*` and `/wgs/*` call: `Authorization: Bearer <access_token>`.
3. When a call returns `401`, call `POST /auth/refresh` once with the refresh token. Each refresh **rotates** the token: the old refresh token stops working.
4. `POST /auth/logout` revokes a refresh token. `DELETE /me` revokes all of them.

Passwords are hashed with Argon2id. After **5 failed logins for one email within 15 minutes**, login returns `429` with `Retry-After`. A wrong email and a wrong password give the same `401 invalid_credentials`, so the API does not reveal which emails exist.

Public endpoints need no token: `/habits`, `/habits/{code}`, `/grid/intensity`, `/meta/*`, `/health`, `/ready`.

---

## 3. Errors

Every error uses RFC 9457 problem JSON with content type `application/problem+json`:

```json
{
  "type": "https://hec.example/errors/password_too_short",
  "title": "Validation failed",
  "status": 422,
  "code": "password_too_short",
  "detail": "Request validation failed.",
  "errors": [{ "field": "password", "code": "password_too_short" }]
}
```

Clients should switch on `code`, not on `detail` (the text may change).

| Status | `code` values | When |
|---|---|---|
| 401 | `missing_token`, `invalid_token`, `invalid_credentials`, `invalid_refresh_token` | No/expired token, wrong login, revoked refresh token |
| 403 | `forbidden` | Internal job endpoint without the right token |
| 404 | `no_profile`, `habit_not_found`, `check_in_not_found`, `quick_win_not_found`, `no_wg`, `not_found` | Missing resource. `no_wg` means "show the create/join WG state". |
| 409 | `email_taken`, `too_many_active_habits`, `habit_not_active`, `one_time_habit`, `managed_by_wg`, `already_in_wg`, `wg_full`, `no_agreement` | Request conflicts with the current state |
| 422 | `password_too_short`, `name_invalid`, `email_invalid`, `terms_not_accepted`, `invalid_invite_code`, `household_size_out_of_range`, `runs_out_of_range`, `postcode_invalid`, `yearly_kwh_invalid`, `occurred_at_needs_offset`, `check_in_out_of_range`, `validation_failed`, plus Pydantic types such as `missing`, `literal_error`, `extra_forbidden` | Invalid input. Unknown fields in a body are rejected. |
| 429 | `too_many_attempts` | Login rate limit (has `Retry-After`) |
| 501 | `not_implemented` | `/auth/password-reset` (reserved path) |
| 503 | `grid_data_not_ready`, `r_service_unavailable` | Data not computed yet (has `Retry-After`) |

---

## 4. Endpoint overview

| Method | Path | Auth | Screen | Purpose |
|---|---|---|---|---|
| POST | `/auth/register` | – | A2 | Create an account (optionally join a WG) |
| POST | `/auth/login` | – | A3 | Log in |
| POST | `/auth/refresh` | – | – | Rotate tokens |
| POST | `/auth/logout` | – | – | Revoke a refresh token |
| POST | `/auth/password-reset` | – | – | Reserved, returns `501` |
| GET | `/me` | ✓ | – | User, WG and settings |
| GET / PUT | `/me/settings` | ✓ | 09 | Privacy switches |
| GET | `/me/export` | ✓ | 09 | GDPR data export |
| DELETE | `/me` | ✓ | 09 | Delete the account |
| PUT | `/me/profile` | ✓ | O1–O7 | Save questionnaire, get the plan |
| GET | `/me/profile` | ✓ | – | Read the answers back |
| GET | `/me/plan/summary` | ✓ | O7, 08 | Plan summary |
| GET | `/me/plan` | ✓ | 02, 05 | Next habit, alternatives, statuses |
| POST | `/me/plan/habits/{code}/start` | ✓ | 02 | Start a habit |
| POST | `/me/plan/habits/{code}/dismiss` | ✓ | 02 | "Not now" (hidden for 14 days) |
| GET | `/me/habits/{code}` | ✓ | 03 | Habit detail and 4-week grid |
| PUT | `/me/habits/{code}/check-ins/{date}` | ✓ | 03 | Check in |
| DELETE | `/me/habits/{code}/check-ins/{date}` | ✓ | – | Undo a check-in |
| GET | `/grid/intensity?date=` | – | 04, 01 | Hourly CO₂ intensity |
| GET | `/me/green-hours?date=` | ✓ | 04 | Personal green window |
| GET | `/me/dashboard` | ✓ | 01 | Home screen in one call |
| GET | `/me/quick-wins` | ✓ | 06 | One-time actions |
| PUT | `/me/quick-wins/{code}` | ✓ | 06 | Mark done / not done |
| POST | `/wgs` | ✓ | 07 | Create a WG |
| POST | `/wgs/join` | ✓ | 07 | Join with an invite code |
| GET | `/wgs/current` | ✓ | 07 | WG overview, challenge, agreement |
| POST | `/wgs/current/leave` | ✓ | 07 | Leave the WG |
| POST | `/wgs/current/invite-code/rotate` | ✓ | 07 | New invite code |
| PUT | `/wgs/current/agreement` | ✓ | 07 | Set agreement rules |
| POST | `/wgs/current/agreement/sign` | ✓ | 07 | Sign the agreement |
| GET | `/me/impact` | ✓ | 08 | Impact summary |
| GET | `/habits` | – | 05 | Habit catalogue |
| GET | `/habits/{code}` | – | 05 | One habit |
| GET | `/meta/green-software` | – | 10 | Measured footprint report |
| GET | `/meta/app-config` | – | – | Minimum app version, feature flags |
| GET | `/health` | – | – | Liveness |
| GET | `/ready` | – | – | Readiness (R reachable, grid data fresh) |

---

## 5. Endpoints in detail

### 5.1 Authentication

#### `POST /auth/register` → `201`

```json
{
  "name": "Lena",
  "email": "lena@example.com",
  "password": "secret123",
  "invite_code": "SONNE-12",
  "accepts_terms": true,
  "terms_version": "2026-11"
}
```

| Field | Rules |
|---|---|
| `name` | 1–50 characters after trimming (`name_invalid`) |
| `email` | Valid format (`email_invalid`), unique ignoring case (`409 email_taken`), stored in lower case |
| `password` | At least 8 characters (`password_too_short`) |
| `invite_code` | Optional, trimmed and uppercased. If it does not exist: `422 invalid_invite_code` and **no account is created**. If the WG is full: `409 wg_full`. |
| `accepts_terms` | Must be `true` (`terms_not_accepted`). The consent time and `terms_version` are stored in the consent log. |

Response (same shape for login and refresh):

```json
{
  "access_token": "eyJhbGciOiJIUzI1NiIs…",
  "refresh_token": "o136fGBp-KC-NLx1gjPb…",
  "expires_in": 900,
  "user": { "id": "5c0f2d1e-8a7b-4c3d-9e1f-2a3b4c5d6e7f", "name": "Lena", "has_profile": false, "wg_id": null }
}
```

`has_profile: false` → show the questionnaire. `true` → go to Home.

#### `POST /auth/login` → `200`
Body: `{ "email": "lena@example.com", "password": "secret123" }`. Errors: `401 invalid_credentials`, `429 too_many_attempts`.

#### `POST /auth/refresh` → `200`
Body: `{ "refresh_token": "…" }`. Returns new tokens; the sent token is revoked. Error: `401 invalid_refresh_token`.

#### `POST /auth/logout` → `204`
Body: `{ "refresh_token": "…" }`.

---

### 5.2 Account and privacy

#### `GET /me` → `200`

```json
{
  "id": "5c0f2d1e-8a7b-4c3d-9e1f-2a3b4c5d6e7f", "name": "Lena", "email": "lena@example.com",
  "has_profile": false, "wg": null,
  "settings": { "share_progress_with_wg": true, "improve_recommendations": false, "reminders": true }
}
```

#### `GET /me/settings` / `PUT /me/settings` → `200`

`PUT` accepts any subset of the three switches and returns all of them:

```json
{ "share_progress_with_wg": true, "improve_recommendations": false, "reminders": true }
```

Defaults: `share_progress_with_wg = true`, `improve_recommendations = false` (GDPR opt-in), `reminders = true`.
Every change of `improve_recommendations` is written to the consent log. It is the **same consent** as `shares_check_ins_anonymously` in the questionnaire.

#### `GET /me/export` → `200`
Everything stored about the user: `account` (without the password hash), `settings`, `consent_log`, `profile`, `plan`, `habit_statuses`, `check_ins`, `quick_wins`, `wg_membership`, plus `exported_at`.

#### `DELETE /me` → `204`
Removes the user from their WG (an empty WG is deleted), revokes all refresh tokens, and deletes the account, settings, consent log, profile, plan, habit statuses, check-ins, quick wins and adherence results.

---

### 5.3 Questionnaire and plan

#### `PUT /me/profile` → `200`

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
  "home_slots": [{ "part": "midday", "days": "weekdays" }],
  "washer_has_delay_timer": false,
  "focus_areas": ["cutting_co2"],
  "nudge_frequency": "few_times_a_week",
  "shares_check_ins_anonymously": true
}
```

| Field | Rules |
|---|---|
| `household_size` | 1–6 (`household_size_out_of_range`) |
| `flat_size`, `hot_water`, `shower_duration`, `heating`, `appliances[]`, `focus_areas[]`, `nudge_frequency`, `home_slots[].part`, `home_slots[].days` | Enum values from requirements section 4 |
| `postcode` | 5 digits or empty (`postcode_invalid`). **Only the first 2 digits are stored** (`postcode_region`). |
| `yearly_kwh` | Optional, > 0 (`yearly_kwh_invalid`) |
| `laundry_loads_per_week`, `dishwasher_runs_per_week` | 0–14 (`runs_out_of_range`). Set to `null` when the matching appliance is not selected. |
| `home_slots` | Optional. **Stored only if `shares_check_ins_anonymously` is `true`**; otherwise dropped (home hours stay on the phone). |
| `shares_check_ins_anonymously` | Updates `improve_recommendations` in settings. |

What happens: the answers are stored, then the API calls R `POST /recommendations` (timeout 1.5 s) and returns the plan summary. If R is unreachable, a rule-based plan is returned with `"fallback": true`; onboarding is never blocked.

Response (R available):

```json
{
  "user_type": null,
  "headline": "Your plan starts with: Lower the thermostat by 1°C.",
  "explanation": "Ranked for your home by the R recommender.",
  "footprint_kg_per_month": null,
  "similar_wgs_kg_per_month": null,
  "first_habits": [
    { "code": "H05", "title": "Lower the thermostat by 1°C", "strength": 3,
      "reason": { "reason_code": "r_recommender", "params": { "co2_kg_per_year": 120.0 },
                  "text": "High impact for your flat setup: ~120 kg CO2 per year (estimated)." },
      "savings": { "co2_kg_per_month": 10.0 } },
    { "code": "H01", "title": "Run laundry in green hours", "strength": 2,
      "reason": { "reason_code": "r_recommender", "params": { "co2_kg_per_year": 13.0 },
                  "text": "Moving this to tomorrow's green window saves ~13 kg CO2 per year (estimated)." },
      "savings": { "co2_kg_per_month": 1.08 } }
  ],
  "model_source": "hand_set_weights_fallback",
  "fallback": false
}
```

- `first_habits` has up to 5 entries in R's ranking order. One-time actions are left out (they are on the Quick wins screen). The app shows the first 3.
- `strength` (1–3) comes from R's `predicted_relevance`: ≥ 0.66 → 3, ≥ 0.33 → 2, otherwise 1.
- `savings.co2_kg_per_month` = R's `est_co2_kg_year` / 12.
- `model_source` is R's own value (`survey_logistic_regression` or `hand_set_weights_fallback`), or `rule_based_fallback` when R was not reachable.
- In the fallback, every reason has `reason_code: "rule_based_fallback"`, `strength` is 1 and `savings` is `null`.

#### `GET /me/profile` → `200`
The stored answers, with `postcode_region` instead of `postcode`, plus `created_on` (plan start date) and `updated_at`. `404 no_profile` before the questionnaire.

#### `GET /me/plan/summary` → `200`
Same body as the `PUT /me/profile` response, from the stored ranking. `404 no_profile` before the questionnaire.

#### `GET /me/plan` → `200`

```json
{
  "next": {
    "code": "H05", "title": "Lower the thermostat by 1°C", "category": "reduction", "topic": "heating",
    "reasons": [{ "reason_code": "r_recommender", "params": { "co2_kg_per_year": 120.0 },
                  "text": "High impact for your flat setup: ~120 kg CO2 per year (estimated)." }],
    "impact": null, "effort": 2, "timing": null
  },
  "alternatives": [
    { "code": "H07", "title": "Stoßlüften instead of a tilted window", "detail": "Reduction · heating", "fit": 1 },
    { "code": "H02", "title": "Dishwasher in green hours", "detail": "Timing · dishwasher", "fit": 1 }
  ],
  "statuses": { "H01": "active", "H05": "next" }
}
```

- Candidates are R's ranking first, then other catalogue habits that fit the user's appliances. Active, dismissed and one-time habits are skipped.
- `next` is the first candidate (`null` when none is left); `alternatives` are up to 3 more.
- A `pairs_with` reason (`"Pairs with H05 · Lower the thermostat by 1°C"`) is added when a paired habit is active.
- `statuses` maps each habit code to `next`, `active`, `automatic` or `dismissed`. A habit becomes `automatic` when R's nightly adherence check marks it `stable`. Dismissals disappear after 14 days.

#### `POST /me/plan/habits/{code}/start` → `200`
Marks the habit `active` (start date = today) and returns the updated `/me/plan` body. Repeating it changes nothing.
Errors: `409 too_many_active_habits` (limit 3), `409 one_time_habit`, `404 habit_not_found`, `404 no_profile`.

#### `POST /me/plan/habits/{code}/dismiss` → `200`
Hides the habit for 14 days and returns the updated `/me/plan` body.

---

### 5.4 Habit detail and check-ins

#### `GET /me/habits/{code}` → `200`

```json
{
  "code": "H01", "status": "active", "started_on": "2026-11-24",
  "automaticity": null, "day": 1, "typical_days": 66,
  "check_ins": {
    "week_starts": ["2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23"],
    "grid": [["none","none","none","none","none","none","none"],
             ["none","none","none","none","none","none","none"],
             ["none","none","none","none","none","none","none"],
             ["none","done","none","none","none","none","none"]]
  },
  "reminder_stages": [
    { "frequency_per_week": 3, "period": "weeks_1_2", "is_current": true },
    { "frequency_per_week": 1, "period": "now", "is_current": false },
    { "frequency_per_week": 0, "period": "soon", "is_current": false }
  ],
  "adherence": null,
  "effect": null
}
```

- `grid`: 4 rows × 7 days, Monday first, oldest week first; the last row is the current week. Values: `none`, `done`, `partial`.
- `automaticity`: R's rolling 2-week adherence rate (0–1) after the nightly job, otherwise `null`.
- `adherence`: `{ "status": "forming|stable|at_risk", "prompt_action": "keep|fade|resume", "method": "R opportunity-based adherence" }` after the nightly job, otherwise `null`.
- `reminder_stages`: the second stage is current when R says `fade`, otherwise the first.
- `effect`: always `null` for now (R has no before/after test yet).

#### `PUT /me/habits/{code}/check-ins/{date}` → `200`

Body (optional): `{ "occurred_at": "2026-11-24T12:20:00+01:00" }` (must include an offset).

```json
{ "state": "done", "co2_saved_kg": 0.25, "streak": 1 }
```

- Only **today and the 2 previous days** are allowed (`422 check_in_out_of_range`). The habit must be active (`409 habit_not_active`).
- `state`: for **timing** habits, `done` if `occurred_at` falls inside one of R's green windows for that day, `partial` if outside. It is `done` when there is no `occurred_at` or no grid data for that day. Other habits are always `done`.
- `co2_saved_kg`: R's per-user estimate (kg/year, saved when the habit was started) ÷ check-ins per year for the habit. `null` for `partial` or when R gave no estimate.
- `streak`: consecutive days (daily habits) or weeks (weekly habits) with a check-in, ending on `date`.
- Sending the same date again overwrites the earlier check-in, so offline queues can replay safely.

#### `DELETE /me/habits/{code}/check-ins/{date}` → `204`
`404 check_in_not_found` if there was none.

---

### 5.5 Green hours

#### `GET /grid/intensity?date=2026-11-24` → `200` (public)

```json
{
  "date": "2026-11-24", "timezone": "Europe/Berlin", "kind": "forecast", "source": "SMARD",
  "generated_at": "2026-11-23T18:05:00+01:00",
  "grams_per_kwh": [380,380,380,380,380,380,380,380,380,380,380,380,180,180,180,380,380,380,380,380,380,380,380,380]
}
```

- 24 values, index = local hour. An hour that R's forecast does not cover is `null`.
- Data comes only from the cached R forecast (see [section 6](#6-how-the-api-uses-the-r-analytics-service)). Before the grid job has run for that date: `503 grid_data_not_ready` with `Retry-After: 3600`.
- `date` defaults to today.

#### `GET /me/green-hours?date=2026-11-24` → `200`

```json
{
  "date": "2026-11-24",
  "window": { "start_hour": 12, "end_hour": 15, "mean_grams_per_kwh": 180 },
  "suggestions": [{ "code": "H01", "title": "Laundry", "detail": "Green window 12:00–15:00", "time": "12:00" }]
}
```

- `window` is the cleanest of R's 3-hour windows that overlaps the user's home hours for that day type. It is `null` when the server does not know the home hours (they are stored only with consent) or has no grid data. In that case the app computes the window on the phone from `/grid/intensity`.
- `suggestions` lists active timing habits for appliances the user owns.

---

### 5.6 Home dashboard

#### `GET /me/dashboard` → `200`

```json
{
  "user_name": "Lena",
  "wg_name": null,
  "weekly_change_kg": -0.25,
  "improvement_vs_last_week": null,
  "daily_kg": [0.0, 0.25, null, null, null, null, null],
  "green_window": { "ends_at": "15:00", "starts_at": "12:00", "habit_code": "H01", "habit_short_name": "laundry" },
  "habit_in_progress": { "code": "H01", "title": "Run laundry in green hours", "day": 1, "automaticity": null, "typical_days": 66 },
  "next_habit": { "code": "H05", "short_name": "thermostat",
                  "reason": { "reason_code": "r_recommender", "params": { "co2_kg_per_year": 120.0 }, "text": "…" } }
}
```

- `daily_kg`: CO₂ **saved** per day this week from check-ins, Monday first; future days are `null`.
- `weekly_change_kg`: minus this week's total saving (negative = saved).
- `improvement_vs_last_week`: (this week − last week) / last week; `null` if last week was 0.
- `green_window`: the cleanest R window today that has not ended yet, with the user's first active timing habit.
- `habit_in_progress`: the most recently started active habit.
- `wg_name`, `green_window`, `habit_in_progress` and `next_habit` can each be `null`.

---

### 5.7 Quick wins

#### `GET /me/quick-wins` → `200` · `PUT /me/quick-wins/{code}` → `200`

`PUT` body: `{ "done": true }` or `{ "done": false }`. Both return the full list:

```json
{
  "done_count": 1, "total": 6,
  "items": [
    { "code": "H17", "title": "Swap remaining bulbs for LEDs", "detail": null, "done": true, "done_at": "2026-11-24", "done_week": 1 },
    { "code": "H21", "title": "Choose a green electricity tariff", "detail": "One decision, big impact", "done": false, "badge": "biggest_impact" },
    { "code": "H22", "title": "Agree on a WG energy agreement", "detail": "Makes habits shared", "done": false, "opens_wg": true }
  ]
}
```

- `done_week` is the week of the plan (week 1 = the week the questionnaire was first saved).
- H22 is done automatically when **every** WG member has signed the agreement. `PUT` on H22 returns `409 managed_by_wg`.
- `PUT` on a code that is not a one-time action returns `404 quick_win_not_found`.

---

### 5.8 WG

All WG endpoints except create and join return the overview below. A user can be in one WG at a time (`409 already_in_wg`); a WG has at most 10 members (`409 wg_full`).

| Endpoint | Body | Result |
|---|---|---|
| `POST /wgs` | `{ "name": "Sonnenhof" }` | `201`, overview with a new invite code (`WORD-NN`) |
| `POST /wgs/join` | `{ "invite_code": "wolke-84" }` (case-insensitive) | `200`, overview · `422 invalid_invite_code` |
| `GET /wgs/current` | – | `200`, overview · `404 no_wg` |
| `POST /wgs/current/leave` | – | `204`. The last member leaving deletes the WG. The leaver's signature is removed. |
| `POST /wgs/current/invite-code/rotate` | – | `200`, overview with a new code (any member can do this) |
| `PUT /wgs/current/agreement` | `{ "rules": [{ "text": "Laundry only in green hours", "habit_code": "H01" }] }` (max 10 rules) | `200`. Resets all signatures. |
| `POST /wgs/current/agreement/sign` | – | `200` · `409 no_agreement` if there are no rules |

Overview:

```json
{
  "id": "9b1e4f2a-…", "name": "Sonnenhof", "invite_code": "WOLKE-84",
  "members": [{ "id": "5c0f2d1e-…", "name": "Lena", "avatar_color": "green_soft", "is_me": true }],
  "challenge": {
    "month": "2026-11", "ends_on": "2026-11-30", "days_left": 6,
    "habit_code": "H01", "title": "30 loads in green hours", "goal": 30, "total": 1,
    "contributions": [{ "member_id": "5c0f2d1e-…", "count": 1 }]
  },
  "agreement": { "code": "H22", "rules": [], "signed_by": [] }
}
```

- `avatar_color` is given in join order: `green_soft`, `lime`, `card`, then repeating.
- **Challenge:** one per WG per month, created the first time the WG is viewed that month. Its habit is the most common active timing habit in the WG (`H01` if there is none). `total` counts `done` check-ins of that habit by current members this month.
- Members with `share_progress_with_wg = false` are **left out of `contributions`** but still counted in `total`.

---

### 5.9 Impact

#### `GET /me/impact` → `200`

```json
{
  "weeks": 1, "co2_saved_kg": 0.2, "automatic_habits": 0, "habits_in_progress": 1,
  "quick_wins": { "done": 1, "total": 6 },
  "comparisons": [], "user_type": null
}
```

`weeks` counts from the plan start. `co2_saved_kg` is the sum over all check-ins. `comparisons` and `user_type` stay empty until R provides before/after tests and k-means types.

---

### 5.10 Catalogue, green software and operations

#### `GET /habits` → `200` · `GET /habits/{code}` → `200`

```json
{
  "version": "2026-12-06",
  "habits": [
    { "code": "H01", "title": "Run laundry in green hours", "category": "timing", "topic": "laundry",
      "effort": 2, "impact": null, "savings": null, "metric": "loads in green hours", "pairs_with": ["H12"] }
  ]
}
```

16 habits for now (H06, H10, H11, H13, H15 and H16 are not defined yet). `topic` is `null` for one-time habits. `effort` is taken from the R catalogue where a habit exists there; `impact` and `savings` are `null` for now.

#### `GET /meta/green-software` → `200`

```json
{
  "sprints": [],
  "metrics": [
    { "icon": "cpu", "title": "CPU per request", "unit": "ms", "change": null, "value": 0.94 },
    { "icon": "cloud", "title": "Response size", "unit": "KB", "change": null, "value": 0.34 },
    { "icon": "zap", "title": "Requests measured", "unit": "requests", "change": null, "value": 15 }
  ],
  "changes": ["R models run in one nightly batch, not per request", "SMARD data cached once a day", "Small payloads, no autoplay media"]
}
```

`metrics` are measured by a middleware on every request (process CPU time and response bytes, medians since the server started). `sprints` and `changes` are edited by hand in `app/data/green_software.json`.

#### `GET /meta/app-config` → `200`
`{ "min_app_version": "1.0.0", "features": { "login_required": true } }` (set in `config.ini` under `[app]`).

#### `GET /health` → `200`
`{ "status": "ok" }`. Does not touch the store or R.

#### `GET /ready` → `200` or `503`
`{ "status": "ready", "checks": { "store": true, "r_service": true, "grid_data_fresh": true } }`.
`503` (with `Retry-After: 60`) when R does not answer `GET /health` or the grid data is older than 26 hours.

---

## 6. How the API uses the R analytics service

R (branch `Feature/Sprint3-R-Analytics-Engine`, `r_service/plumber.R`, port 8001) does **all** data analysis. The API never fits or scores a model; it sends data to R, stores what R returns, and serves it.

```
iOS app ──▶ FastAPI /v1 ──▶ Repository (PostgreSQL on Neon; in memory for tests)
                 │
                 ├─ sync, only on PUT /me/profile ──▶ R POST /recommendations
                 └─ scheduled jobs ──────────────────▶ R POST /jobs/nightly, GET /green-hours, POST /habit-trends
```

| R endpoint | Called when | Sent | Stored and used for |
|---|---|---|---|
| `POST /recommendations` | `PUT /me/profile` (1.5 s timeout) and for every user in the nightly job | Profile in R's format (below) | Ranking with `predicted_relevance`, `est_co2_kg_year`, `why_this` → plan, plan summary, dashboard, CO₂ per check-in |
| `GET /green-hours` | Grid job, and in the nightly job | – | Hourly forecast and R's 3-hour green windows per Berlin date → `/grid/intensity`, check-in state, green hours, dashboard |
| `POST /habit-trends` | Nightly job | One row per user, active habit and **completed** week (up to 8): `user_id`, `habit_id`, `week_start`, `due_opportunities`, `completed_opportunities` | Adherence `status`, `prompt_action`, `rolling_2wk_rate` → `automatic` status, `automaticity`, reminder stage |
| `POST /jobs/nightly` | Nightly job | – | R's own SMARD ingest, forecast and back-test outputs |
| `GET /health` | `GET /ready` | – | – |

**Profile mapping** (questionnaire → R `recommend_habits()`):

| R field | From |
|---|---|
| `household_size` | `household_size` |
| `has_washing_machine` / `has_dishwasher` | `"washer"` / `"dishwasher"` in `appliances` |
| `has_heating_control` | Always `true` (the questionnaire has no thermostat question yet) |
| `heating_type` | `gas_central` → `gas`, `district` → `district`, `electric_heaters` and `heat_pump` → `electric` |
| `hot_water_type` | `electric_instant` and `electric_tank` → `electric_boiler`, otherwise `central` |
| `completed_habits` | Active habits and done quick wins, as R habit IDs |
| `dismissed_habits` | Dismissed habits, as R habit IDs |

**Habit code mapping.** R numbers its 12 habits differently from the app. The mapping lives in `app/data/habits.json` (`r_habit_id`):

| API | R | | API | R |
|---|---|---|---|---|
| H01 laundry | H01 | | H14 power strips | H08 |
| H02 dishwasher | H02 | | H17 LEDs | H09 |
| H03 charging | H03 | | H18 timer plug | H10 |
| H05 thermostat | H04 | | H20 radiators | H11 |
| H07 Stoßlüften | H06 | | H22 WG agreement | H12 |
| H09 showers | H07 | | | |

R's H05 (heating setback) has no API code and is skipped. API H04, H08, H12, H19 and H21 have no R habit, so R never ranks them.

**When R is down:** `PUT /me/profile` and the nightly refresh store a rule-based ranking (thermostat, Stoßlüften, laundry, showers, power strips, …, filtered by appliances) marked `fallback: true`. Grid and adherence data keep their last stored values. `/ready` reports `r_service: false`.

**Training consent:** the R nightly batch currently trains only on its own data, so no user data is sent for training. The data sent to `/recommendations` and `/habit-trends` is used to score that user's own plan, which the requirements allow without `improve_recommendations`.

---

## 7. Internal job endpoints

For the scheduler only. They are not in the OpenAPI spec and must not be exposed through the public reverse proxy. Each needs the header `X-Internal-Token: <internal_token from config.ini>`; without it (or when no token is configured) they return `403`.

| Endpoint | Schedule (Europe/Berlin) | Does |
|---|---|---|
| `POST /internal/jobs/grid` | Daily after R's forecast (~17:30) | Caches R `/green-hours`. Returns `{ "days": ["2026-11-24"], "is_stale": false }`; `503 r_service_unavailable` if R is down. |
| `POST /internal/jobs/nightly` | 02:00, or the cleanest hour R forecasts | Runs R's batch, refreshes grid data, every user's ranking and adherence. Returns a report per step; a failing step is reported, not fatal. |

The same jobs can be run from the command line: `python -m app.jobs grid` or `python -m app.jobs nightly`.

---

## 8. Storage

All data is stored in **PostgreSQL on Neon** (`neondb`, Frankfurt); schema: [`DATABASE.md`](DATABASE.md) and
`db/migrations/`. The API connects as the `app_api` role with the connection string in `config.ini`. It uses one
`Repository` interface, so the tests run the same endpoints against an in-memory store or a PostgreSQL test
database. Request metrics are buffered and written to `api_metrics` in batches. User and WG ids are UUIDs.

---

## 9. Differences from API_REQUIREMENTS.md

| Requirement | Current behaviour | Reason |
|---|---|---|
| 22 habits in `/habits` | 16 | H06, H10, H11, H13, H15, H16 are not defined anywhere in the repo |
| `user_type` (k-means) | `null` | R has no `/cluster/assign` endpoint yet |
| `footprint_kg_per_month`, `similar_wgs_kg_per_month` | `null` | Not computed by R yet |
| Habit `impact`, `savings` in `/habits` | `null` | Not provided per habit by R yet (per-user savings are in the plan summary) |
| `effect` (before/after), Impact `comparisons` | `null` / `[]` | R has no before/after test yet |
| `automaticity` (Lally curve) | R rolling 2-week adherence rate | Interim value until R provides the curve |
| `/grid/intensity` `kind` = `actual` / `mixed` | Always `forecast` | R exposes only the forecast snapshot |
| Green-software metrics per session / user / day | Per request, since server start | Aggregation per user-day needs the database |
| Localised `text` (`Accept-Language: de`) | English only | Clients localise from `reason_code` |
| `Idempotency-Key` on `POST` creates | Not supported | Retried writes are already `PUT` or idempotent |
| `/auth/password-reset` | `501` | No design yet |
| Internal R paths (`/cluster/assign`, `/recommend/initial`, `/batch/nightly`, `/forecast/intensity`) | The API uses the paths R actually has: `/recommendations`, `/jobs/nightly`, `/green-hours`, `/habit-trends` | Matches the R service as built |
