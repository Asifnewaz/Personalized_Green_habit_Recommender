# Middleware ↔ R: API list

## R APIs the middleware calls

Base URL: `HEC_R_SERVICE_URL` (default `http://localhost:8001`)

| # | API | Middleware sends | Middleware gets back |
|---|---|---|---|
| 1 | `GET /green-hours` | – | `issue_time`, `is_stale`, `hours[]`: `datetime`, `forecast_co2_g`, `green_window_id`, `window_grid_status` |
| 2 | `POST /recommendations` | `household_size`, `has_washing_machine`, `has_dishwasher`, `has_heating_control`, `heating_type`, `hot_water_type`, `completed_habits[]`, `dismissed_habits[]` | `model_source`, `forecast_source`, `recommendations[]`: `habit_id`, `predicted_relevance`, `est_co2_kg_year`, `why_this` |
| 3 | `POST /habit-trends` | `checkins[]`: `user_id`, `habit_id`, `week_start`, `due_opportunities`, `completed_opportunities` | `trends[]`: `user_id`, `habit_id`, `status`, `prompt_action`, `rolling_2wk_rate`, `weeks_tracked` |
| 4 | `POST /jobs/nightly` | – | `status` |
| 5 | `GET /health` | – | `status` |

## Internal middleware APIs (called by a scheduler)

Header: `X-Internal-Token`

| API | When (Europe/Berlin) | Calls |
|---|---|---|
| `POST /internal/jobs/grid` | Daily, about 18:00 | R API 1 |
| `POST /internal/jobs/nightly` | Daily, 02:00 | R APIs 4, 1, 2 and 3, in that order |
