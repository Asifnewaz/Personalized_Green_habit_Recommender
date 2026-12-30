# Middleware ↔ R API: what data we need from R

Home Energy Coach · 30 Dec 2026
Checked against `Software/backend/app/r_client.py` (middleware) and `r_service/` (R) on the `development` branch.

The iOS app never talks to R. The FastAPI middleware calls R, stores the answers, and serves them to the app.

```
iOS app ──▶ Middleware (FastAPI) ──▶ R service (plumber, port 8001, internal only)
```

## 1. Overview

| # | R endpoint | Data we need | When it is called | Time limit | Used in the app |
|---|---|---|---|---|---|
| 1 | `GET /green-hours` | Hourly CO₂ forecast and green windows | Grid job, daily | 10 s | Green Hours, Home, rating of check-ins |
| 2 | `POST /recommendations` | Ranked habits with CO₂ saving per year | When the questionnaire is saved, and nightly for each user | 1.5 s | Your plan, Plan, Home, CO₂ saved |
| 3 | `POST /habit-trends` | Adherence status per habit | Nightly | 30 s | Habit strength, reminders, "automatic" habits |
| 4 | `POST /jobs/nightly` | Nothing for the app; starts R's own batch | Nightly, before 1–3 | 15 min | – |
| 5 | `GET /health` | "R is alive" | On `GET /v1/ready` | 1.5 s | – |

All five endpoints already exist in `r_service/plumber.R`. `GET /evaluation` exists too, but the middleware does not use it.

**Must be fixed in R before the app gets complete data:** see [section 4](#4-changes-needed-in-r).

### Rules for every endpoint

- JSON with `snake_case` keys. Single values must be plain values, not arrays (`@serializer unboxedJSON`).
- Times are ISO 8601 in UTC, e.g. `2026-12-28T23:00:00Z`. The middleware converts them to Europe/Berlin.
- A missing value may be `null`, `"NA"` (only for `green_window_id`) or left out.
- Errors need HTTP status 400 or higher. A `200` with an error text inside would be treated as valid data.

## 2. Endpoints in detail

### 2.1 `GET /green-hours`: CO₂ forecast

**Request:** no parameters.

**Response**

```json
{
  "status": "ok",
  "issue_time": "2026-12-28T17:00:00Z",
  "expiry": "2026-12-29T23:00:00Z",
  "is_stale": false,
  "hours": [
    { "datetime": "2026-12-28T23:00:00Z", "forecast_co2_g": 312.4, "green_window_id": null, "window_grid_status": null },
    { "datetime": "2026-12-29T11:00:00Z", "forecast_co2_g": 181.0, "green_window_id": 1, "window_grid_status": "green" }
  ]
}
```

| Field | Type | Needed | Meaning |
|---|---|---|---|
| `issue_time` | time | yes | When the forecast was made |
| `is_stale` | bool | yes | `true` once the forecast has expired |
| `hours[].datetime` | time | yes | Start of the hour |
| `hours[].forecast_co2_g` | number | yes | g CO₂ per kWh. Rows without it are skipped. |
| `hours[].green_window_id` | 1, 2, 3 or null | yes | Same number for the 3 hours of one window; 1 = cleanest |
| `hours[].window_grid_status` | `green`, `moderate`, `high` or null | optional | How clean the window is in absolute terms |

**Without a forecast:** R returns `404`, the middleware keeps the last stored forecast, and the app shows "forecast isn't ready yet" for days without data.

### 2.2 `POST /recommendations`: ranked habits

**Request** (built from the questionnaire)

```json
{
  "household_size": 3,
  "has_washing_machine": true,
  "has_dishwasher": true,
  "has_heating_control": true,
  "heating_type": "gas",
  "hot_water_type": "central",
  "completed_habits": ["H01"],
  "dismissed_habits": ["H07"]
}
```

| Field | Values |
|---|---|
| `household_size` | 1–6 |
| `heating_type` | `gas`, `district`, `electric` |
| `hot_water_type` | `central`, `electric_boiler` |
| `has_heating_control` | Always `true`; the questionnaire doesn't ask |
| `completed_habits` | Active habits and done one-time actions, as **R habit IDs** |
| `dismissed_habits` | Habits the user postponed, as **R habit IDs** |

R also reads `schedule_fit` (0–1). The middleware doesn't send it, so R uses its default, 0.75.

**Response**

```json
{
  "model_source": "hand_set_weights_fallback",
  "forecast_source": "latest_forecast",
  "count": 1,
  "recommendations": [
    {
      "habit_id": "H04",
      "predicted_relevance": 0.893,
      "est_co2_kg_year": 132.1,
      "why_this": "High impact for your flat setup: ~132.1 kg CO2 per year (estimated)."
    }
  ]
}
```

| Field | Type | Needed | Used for |
|---|---|---|---|
| `recommendations[]` | list, best first | yes | Order of the plan |
| `habit_id` | R habit ID | yes | Translated to the app's code (section 3) |
| `predicted_relevance` | 0–1 | yes | Dots: ≥ 0.66 → 3, ≥ 0.33 → 2, otherwise 1 |
| `est_co2_kg_year` | number, kg | yes | **Only source of "CO₂ saved".** Divided by check-ins per year when the user checks in |
| `why_this` | text | yes | Reason shown to the user |
| `model_source` | `survey_logistic_regression` or `hand_set_weights_fallback` | yes | Passed on in the plan summary |
| `forecast_source` | `latest_forecast` or `default_intensities` | optional | Stored only |

**If R fails or needs more than 1.5 s:** the middleware uses a fixed rule-based order, without CO₂ values.

### 2.3 `POST /habit-trends`: adherence

**Request:** one row per user, active habit and **completed** week (Monday to Sunday), up to 8 weeks back.

```json
{
  "checkins": [
    { "user_id": "u_461d", "habit_id": "H01", "week_start": "2026-12-14", "due_opportunities": 1, "completed_opportunities": 1 },
    { "user_id": "u_461d", "habit_id": "H05", "week_start": "2026-12-14", "due_opportunities": 7, "completed_opportunities": 5 }
  ]
}
```

> `habit_id` here is the **app's code**, not the R ID. R must return it unchanged and must not look it up in its own catalogue.

**Response**

```json
{
  "status": "ok",
  "trends": [
    { "user_id": "u_461d", "habit_id": "H05", "status": "forming", "prompt_action": "keep", "rolling_2wk_rate": 0.714, "weeks_tracked": 1 }
  ]
}
```

| Field | Values | Used for |
|---|---|---|
| `user_id`, `habit_id` | as sent | Matching the result |
| `status` | `forming`, `stable`, `at_risk` | `stable` turns the habit into "automatic" |
| `prompt_action` | `keep`, `fade`, `resume` | `fade` moves reminders to the next stage |
| `rolling_2wk_rate` | 0–1 | Habit strength in % |
| `weeks_tracked` | integer | Stored only |

R's rule: `stable` = the last 3 weeks were all at 70 % or more. `at_risk` = at least 3 weeks tracked and the 2-week rate is below 70 %. Everything else is `forming`.

### 2.4 `POST /jobs/nightly`: run R's batch

**Request:** no body. R runs SMARD ingest, forecast, back-test and, with survey data, model training.

**Response:** `{ "status": "success", ... }`. The middleware only logs it. On failure R must return `500`.

### 2.5 `GET /health`

**Response:** `{ "status": "healthy", ... }`. Any `200` with valid JSON counts as alive.

## 3. Habit IDs: app and R use different numbers

The middleware translates them (`Software/backend/app/data/habits.json`).

| R ID | R habit | App code |
|---|---|---|
| H01 | Laundry in green hours | H01 |
| H02 | Dishwasher in green hours | H02 |
| H03 | Device charging in green hours | H03 |
| H04 | Lower thermostat by 1 °C | **H05** |
| H05 | Heating setback at night or away | **none, dropped** |
| H06 | Stoßlüften | **H07** |
| H07 | Shorter warm showers | **H09** |
| H08 | Power strips off at night | **H14** |
| H09 | Install LED bulbs | **H17** |
| H10 | Timer plug or smart power strip | **H18** |
| H11 | Bleed radiators | **H20** |
| H12 | WG energy agreement | **H22** |

App habits without an R match: H04 batch cooking, H08 doors closed, H12 wash at 30 °C, H19 fridge seals, H21 green tariff. They get no ranking and no CO₂ value.

## 4. Changes needed in R

### 4.1 Return all 12 habits, not 5 (important)

`plumber.R` calls `recommend_habits(..., top_n = 5)`. For a 3-person flat with gas heating, washer and dishwasher, the hand-set weights and default grid intensities give this top 5:

| Rank | R ID | What happens |
|---|---|---|
| 1 | H12 WG agreement | One-time action, not shown in the plan |
| 2 | H05 heating setback | No app code, dropped |
| 3 | H08 power strips | Shown |
| 4 | H04 thermostat | Shown |
| 5 | H06 Stoßlüften | Shown |

Only 3 of 5 are usable. Laundry (H01) ranks 12th, so a user who starts it gets **no CO₂ value at all**.

**Change:** `top_n = 12` in `POST /recommendations`.

### 4.2 Cover the whole of tomorrow in Berlin time (important)

R forecasts 24 hours from the last SMARD hour. The app needs hours 00–23 of **one Berlin day**. Example: a forecast starting at 18:00 Berlin time covers only 6 hours of today and 18 of tomorrow.

A green window over midnight is also cut in two: 23:00–02:00 becomes 23–24 on one day and 0–2 on the next.

**Change:**
- Forecast up to 23:00 Berlin time tomorrow.
- Pick the green windows separately for each Berlin day.
- Have it ready by about 18:00.

### 4.3 Feed the better forecast model

The best model from `Software/r_analysis` (`reg_arima_cal`, average error 28.8 g/kWh) needs the day-ahead columns `fc_wind_solar` and `fc_load`. `smard_uba_ingest.R` doesn't create them, so the service falls back to simpler models.

**Change:** add both columns to the ingest, including the hours to be forecast.

### 4.4 Add an app code for heating setback (R H05)

Team decision: either add this habit to the app, or remove it from the R catalogue.

## 5. Data the app can show, but R doesn't provide yet

These fields are `null` or empty today, and the app hides them. The R endpoints for them **do not exist**; the shapes come from `API_REQUIREMENTS.md`, and the middleware would need a small extension too.

| Data | Example | Screen | Priority (suggestion) |
|---|---|---|---|
| Before/after effect per habit | `{ "before": 0.20, "after": 0.75, "metric": "loads in green hours" }` | Habit, Impact | Medium |
| Impact level per habit, 1–3 | `3` | Plan | Medium; can be derived from `est_co2_kg_year` |
| Footprint, own and similar WGs | `110` and `125` kg CO₂ per month | Your plan | Low |
| User type | `"Heating-heavy"` | Your plan, Impact | Not planned: k-means was dropped from the scope |

## 6. Connecting R to the middleware

1. Start R from the repository root: `docker compose up -d --build r-analytics`
2. Give the middleware its address: `HEC_R_SERVICE_URL=http://r-analytics:8001` if both run in the same Docker network, otherwise `http://localhost:8001`. Keep port 8001 closed to the internet.
3. Fill in the data once: `python -m app.jobs nightly`
4. Check `GET /v1/ready`: `r_service` and `grid_data_fresh` must both be `true`.

Daily schedule (Europe/Berlin):

| Time | Command | Does |
|---|---|---|
| About 18:00 | `python -m app.jobs grid` | Copies R's **stored** forecast. R must have made a new one first. |
| 02:00 | `python -m app.jobs nightly` | R batch, then forecast, rankings and adherence |

`python -m app.jobs grid` does not start a new forecast. For a fresh one at 18:00, call R's `POST /jobs/nightly` first.

## 7. Checklist for the R side

- [ ] `/recommendations` returns all eligible habits, each with `est_co2_kg_year`
- [ ] `/recommendations` answers in under 1.5 s
- [ ] `/green-hours` covers 00–23 Berlin time of tomorrow by about 18:00
- [ ] No green window crosses midnight
- [ ] Day-ahead wind, solar and load data are part of the ingest
- [ ] `/habit-trends` returns `user_id` and `habit_id` unchanged
- [ ] Errors use status 400 or higher
