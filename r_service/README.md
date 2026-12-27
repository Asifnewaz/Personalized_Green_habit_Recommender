# Home Energy Coach — R Analytics Service (`r_service`)

Decoupled R microservice (`plumber` + batch scripts) for the **Home Energy Coach** project (High Integrity Systems, WS 2026/27 — FUAS). It ingests German electricity mix data from SMARD weighted by UBA emission factors, forecasts 24-hour grid CO₂ intensity and 3-hour green windows, generates explainable habit recommendations, and tracks opportunity-based habit adherence.

## Service Architecture & Modules

* `plumber.R` — HTTP API exposing health, nightly batch trigger, forecast/green-window lookup, recommendations, habit adherence trends, and forecast evaluation endpoints.
* `R/nightly_batch.R` — End-to-end orchestrator (`execute_nightly_batch()`) running SMARD+UBA ingestion, 24-hour CO₂ forecasting, optional logistic regression retraining (`>= 30` survey respondents), and a smoke-test recommendation check.
* `R/smard_uba_ingest.R` — Fetches hourly generation series from Bundesnetzagentur SMARD and computes CO₂ intensity (`g CO2/kWh`) using UBA-aligned emission factors (`1100` lignite, `810` hard coal, `400` natural gas, `650` other conventional).
* `R/forecast_co2.R` — Builds `msts` (`24h` + `168h`) series, runs rolling-origin back-tests, supports `reg_arima_cal` when day-ahead wind/solar/load columns (`fc_wind_solar`, `fc_load`) are present with fallback to `harmonic_arima` / `stl_ets` / `snaive_24h`, and identifies up to three non-overlapping 3-hour green windows.
* `R/grid_status.R` — Shared grid intensity band classification (`classify_grid_status()`).
* `R/recommend_habits.R` — Filters habits by prerequisites/exclusions, normalizes annual CO₂ savings (`kg CO2/yr`), scores relevance via trained `stats::glm` (or hand-set fallback weights), and provides `precision_at_k()` and `evaluate_precision_at_k()`.
* `R/adherence.R` — Computes opportunity-based adherence (`forming`, `stable`, `at_risk`) and prompt actions (`keep`, `fade`, `resume`).

## API Endpoints

* `GET /health` — Service health and running R version.
* `POST /jobs/nightly` — Runs `execute_nightly_batch(n_weeks = 7, horizon_hours = 24, top_n = 5)` and writes snapshot/metric outputs.
* `GET /green-hours` — Returns stored 24-hour forecast, `issue_time`, `expiry`, and read-time `is_stale` flag.
* `POST /recommendations` — Accepts user profile JSON and returns top habit recommendations (using fresh forecast snapshot intensities when available, or default intensities if missing/stale).
* `POST /habit-trends` — Accepts `checkins` records and returns `evaluate_habit_adherence()` results.
* `GET /evaluation` — Returns stored forecast back-test metrics (`forecast_model_metrics.csv`).

> **Startup Note:** After starting the service or container, call `POST /jobs/nightly` once so initial snapshot files (`co2_forecast_24h.csv` and `forecast_model_metrics.csv`) exist for `GET /green-hours` and `GET /evaluation`.

## Running Locally & Tests

From the repository root in PowerShell:

```powershell
# Run unit tests
Rscript -e "testthat::test_dir('r_service/tests/testthat')"

# Run nightly batch via CLI
Rscript r_service/R/nightly_batch.R

# Start the Plumber API on port 8001
Rscript -e "pr <- plumber::plumb('r_service/plumber.R'); pr$run(host = '0.0.0.0', port = 8001)"
```

## Docker Setup

From the repository root, use `docker-compose.yml` to build and run the `r-analytics` service on port `8001` with persistent volumes for `outputs` (`/app/r_service/outputs`) and `models` (`/app/r_service/models`):

```powershell
# Build and start the r-analytics container in the background
docker compose up -d --build r-analytics

# Check container health and logs
docker compose ps
docker compose logs -f r-analytics

# Stop the service (volumes persist across restarts/rebuilds)
docker compose stop r-analytics
```
