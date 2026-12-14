# R analytics – Home Energy Coach

## Time series: Green Hours forecast

**Goal.** Every day by 18:00, forecast tomorrow's hourly CO₂ intensity of the German
grid (24 values, g CO₂/kWh) and find the greenest window. This feeds
`GET /grid/intensity` and `GET /me/green-hours` (see `../backend/API_REQUIREMENTS.md` §5.6).

| Step | Script | What it does | Report output |
|---|---|---|---|
| 1 | `01_prepare_data.R` | SMARD CSV downloads (2023 → today) → one hourly table with CO₂ intensity, wind/solar/load actuals and day-ahead forecasts | Data section, emission-factor table |
| 2 | `02_explore.R` | Plots, daily/weekly/yearly seasonality, STL decomposition, ACF | EDA figures |
| 3 | `03_baselines.R` | Seasonal naive (yesterday, last week), 7-day hourly mean | The bar every model must beat |
| 4 | `04_models.R` | MSTL + ETS, MSTL + ARIMA, ARIMA + Fourier terms (24 h & 168 h); TBATS tested and dropped (unstable). Best: MSTL + ARIMA, MAE 78.1 (−10% vs baseline) | Model comparison |
| 4b | `04b_final_model.R` | Fits the final MSTL + ARIMA once on the newest 8 weeks, saves it (`models/mstl_arima_model.rds`), reloads it and forecasts tomorrow + green window | Model demo, forecast figure |
| 5 | `05_regression.R` | Regression on SMARD day-ahead forecasts (wind + solar share of load, load) with ARIMA errors; variants with Fourier terms and calendar inputs. **Final model `reg_arima_cal`: MAE 28.8 (−67% vs baseline, −63% vs step 4)** | Best model |
| 5b | `05b_final_model.R` | Fits the final model once, saves `models/reg_arima_model.rds`, forecasts tomorrow + green window | Model demo, forecast figure |
| 6 | `06_evaluate.R` | All 8 models compared; Diebold-Mariano tests, 80%/95% interval coverage, error by hour/month/day type, residual checks, worst days, CO₂ saved for app users | Evaluation chapter |
| 7 | `plumber.R` | Nightly job writes the forecast; API returns 24 values + window | Integration with FastAPI |

`00_helpers.R` holds the shared forecast setting (18:00 cut-off, 365 test days) and scoring, used from step 4 on.

**Packages.** readr, dplyr, tidyr, lubridate, ggplot2, patchwork; from step 2: `forecast` (MSTL, Fourier terms, ARIMA, TBATS).

**Data.** SMARD.de, Bundesnetzagentur (CC BY 4.0), downloaded as hourly CSVs (one per category and year) into `data/`. `extras/smard_api_fetch.R` is an alternative that pulls the same data from SMARD's JSON API, for the nightly job later. SMARD has no CO₂ series, so step 1
computes it: Σ(generation × emission factor) / Σ generation. Factors and their
derivation are documented at the top of `01_prepare_data.R`.

**Review.** `AUDIT_GUIDE.md` lists every definition, parameter, reported number and known weakness, so the analysis can be checked independently. `PROGRESS_time_series.md` is the plain-language summary.
