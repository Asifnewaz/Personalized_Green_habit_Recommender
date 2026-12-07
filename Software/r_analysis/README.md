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
| 4 | `04_models.R` | ARIMA + Fourier terms (24 h & 168 h), MSTL + ETS, TBATS (`forecast` package) | Model comparison |
| 5 | `05_regression.R` | Dynamic regression: intensity ~ forecast wind, solar, load (SMARD day-ahead) + ARIMA errors | Best model |
| 6 | `06_evaluate.R` | Rolling-origin backtest: forecast issued 18:00 for next day; MAE, RMSE, MAPE, **green-window hit rate** | Evaluation chapter |
| 7 | `plumber.R` | Nightly job writes the forecast; API returns 24 values + window | Integration with FastAPI |

**Packages.** readr, dplyr, tidyr, lubridate, ggplot2, patchwork; from step 2: `forecast` (MSTL, Fourier terms, ARIMA, TBATS).

**Data.** SMARD.de, Bundesnetzagentur (CC BY 4.0), downloaded as hourly CSVs (one per category and year) into `data/`. `extras/smard_api_fetch.R` is an alternative that pulls the same data from SMARD's JSON API, for the nightly job later. SMARD has no CO₂ series, so step 1
computes it: Σ(generation × emission factor) / Σ generation. Factors and their
derivation are documented at the top of `01_prepare_data.R`.
