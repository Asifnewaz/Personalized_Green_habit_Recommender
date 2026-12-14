# Audit guide – Green Hours time-series forecast

**Purpose of this file:** let an independent reviewer (human or AI) check what was done, how, and whether the conclusions hold. It lists every definition, parameter, data source, reported number and assumption, together with where to verify each one and the weak points a reviewer should challenge.

**Scope:** `Software/r_analysis/` in the repository `Asifnewaz/Personalized_Green_habit_Recommender`, branch `development`, commits `a20d73c` (step 1), `279152c` (steps 2–3) and `f07c9f5` (steps 4–6). Analysis done 6–8 December 2026.

**Reviewer instructions:** treat every number below as a claim to verify, not a fact. Section 9 lists the checks that matter most, and section 10 lists the weaknesses already known. Report any figure you cannot reproduce exactly.

---

## 1. Task definition

| Item | Definition |
|---|---|
| Target variable | Hourly CO₂ intensity of German electricity **generation**, g CO₂/kWh (`g_per_kwh`) |
| Forecast | Every day at 18:00 Europe/Berlin, forecast the **next local day, hours 00–23** (24 values) |
| Information set at 18:00 | Actual data up to **16:00 of today** (`KNOWN_UNTIL = 16`), plus SMARD day-ahead forecasts for today and tomorrow |
| Horizon | 8 to 31 hours after the last known value (`H_AHEAD = 31`, last 24 steps used) |
| Use in the app | API `GET /grid/intensity` returns the 24 values; the app picks the greenest 3-hour window (see `../backend/API_REQUIREMENTS.md` §5.6) |

---

## 2. Data

**Source:** SMARD.de (Bundesnetzagentur), licence CC BY 4.0. Downloaded manually from the SMARD download centre on 6 Dec 2026, hourly resolution, region Deutschland, one CSV per category and year (2023, 2024, 2025, 2026), 16 files in `data/`.

| Category (German file prefix) | Columns used |
|---|---|
| `Realisierte_Erzeugung` – actual generation by source (MWh/h) | biomass, hydro, wind offshore, wind onshore, solar, other renewables, nuclear, lignite, hard coal, gas, pumped storage, other conventional |
| `Prognostizierte_Erzeugung_Day-Ahead` – day-ahead generation forecast | total, wind + solar, wind offshore, wind onshore, solar, other |
| `Realisierter_Stromverbrauch` – actual load | load, load incl. pumped storage, pumped storage, residual load |
| `Prognostizierter_Stromverbrauch` – day-ahead load forecast | load, residual load |

**Processed file:** `data/processed/smard_hourly.csv` (34,488 rows + header; first 16 hex digits of its SHA-256: `44be0404899eceee`). Actuals cover 1 Jan 2023 00:00 to **6 Dec 2026 22:00** local time; day-ahead forecasts reach 7 Dec 2026 23:00.

**File format quirks handled in `01_prepare_data.R`:** semicolon separator, German numbers (`45.123,38`), `-` = missing, UTF-8 BOM, local time labels. Daylight-saving days have 23 or 25 rows; the autumn 02:00 label appears twice.

**Time handling:** UTC time = UTC time of the first row in each yearly file + 1 hour per row (each yearly file has no gaps). The script stops if converting back to local time does not reproduce SMARD's own labels exactly.

**Quality checks done (verify):** no gaps in history; nuclear empty after 15 Apr 2023 (shutdown), set to 0; negative residual load in ~950 hours is genuine (renewables exceed load); 14 negative values in the day-ahead "Sonstige" column (not used as an input).

---

## 3. Target construction (step 1)

```
g_per_kwh = Σ (generation_source × EF_source) / Σ generation_source
```
over all sources **except pumped storage**. That energy was already counted when the water was pumped up, so including it would double count.

| Source | Emission factor EF (g CO₂/kWh electricity) | Derivation |
|---|---|---|
| Lignite | 1100 | UBA fuel factor ~113 t CO₂/TJ = 0.407 kg/kWh_th ÷ efficiency 0.37 |
| Hard coal | 810 | ~94 t/TJ = 0.340 kg/kWh_th ÷ 0.42 |
| Natural gas | 400 | ~56 t/TJ = 0.201 kg/kWh_th ÷ 0.50 |
| Other conventional | 650 | team assumption (oil, waste, mine gas) |
| All renewables, nuclear | 0 | direct emissions only; biomass treated as biogenic |

An hour gets a value only if lignite, hard coal, gas, wind onshore and solar are all reported.

**Resulting yearly generation-weighted means (verify with `01_prepare_data.R` console output):** 2023: 336, 2024: 312, 2025: 304, 2026 (to 6 Dec): 301 g/kWh. Renewable share 56.7%, 60.0%, 60.2%, 60.7%.

---

## 4. Pipeline and exact settings

Run in this order from `Software/r_analysis/` (working directory = that folder). Runtimes were measured in a Linux container.

| Step | Script | Runtime | Main outputs |
|---|---|---|---|
| 1 | `01_prepare_data.R` | ~10 s | `data/processed/smard_hourly.csv`, `figures/01_*` |
| 2 | `02_explore.R` | ~1 min | `figures/02_*`, console numbers |
| 3 | `03_baselines.R` | ~10 s | `results/03_*`, `figures/03_*` |
| 4 | `04_models.R` | ~12 min | `results/04_forecasts.csv`, `results/04_model_metrics.csv`, `figures/04_*` |
| 4b | `04b_final_model.R` | ~5 s | `models/mstl_arima_model.rds` (git-ignored) |
| 5 | `05_regression.R` | ~4 min | `results/05_forecasts.csv`, `results/05_metrics.csv`, `figures/05_*` |
| 5b | `05b_final_model.R` | ~5 s | `models/reg_arima_model.rds` (git-ignored), tomorrow's forecast |
| 6 | `06_evaluate.R` | ~2 min | `results/06_*`, `figures/06_*` |

`00_helpers.R` is shared by steps 4–6 and holds the grid construction, cut-off, test set, scoring and inputs.

**Shared backtest design (`00_helpers.R`):**
- Data arranged as a day × hour grid (24 columns). For DST days the doubled autumn hour is averaged; the missing spring hour is NA in `Y` (used for scoring) and linearly interpolated in `Yi`/`flat_series()` (used for model inputs).
- **Test set:** the last 365 complete days, **5 Dec 2025 to 5 Dec 2026** (`test_targets()`). Days with any NA in `Y` (the 23-hour spring DST day) are excluded.
- **Cut-off:** for target day *i*, the last training value is day *i−1* at 16:00 (`cutoff_index()`).
- **Training window:** the last 8 weeks (1,344 hours) before the cut-off: a rolling window, not an expanding one.
- **Refits:** MSTL models refit daily. ARIMA-type models: `auto.arima` re-estimated every 7th test day; on other days `Arima(y, model = fit, xreg = …)` re-applies the fitted parameters to the newest data without re-estimation.
- Forecasts are clamped at ≥ 0.

**Models:**

| Name | Step | Definition |
|---|---|---|
| `baseline_latest` | 3 | today's hours 00–16 and yesterday's hours 17–23, copied to tomorrow |
| `baseline_mean28` (also `mean7`, `week` in step 3 only) | 3 | mean of the same hour over the last 28 (7) available days; `week` = same hour 7 days earlier |
| `mstl_ets` / `mstl_arima` | 4 | `forecast(mstl(msts(y, c(24,168))), method = "ets"/"arima")` |
| `arima_fourier` | 4 | `auto.arima(y, xreg = fourier(y, K = c(10, 4)), seasonal = FALSE)`; K chosen by AICc on the **first** training window only, from {4,6,8,10} × {2,4,6} |
| `tbats` | 4 | tested, then disabled (`RUN_TBATS = FALSE`), see section 10 |
| `reg_lm` | 5 | `lm(y ~ ws_share + ws_share² + load_gw)` |
| `reg_arima` | 5 | `auto.arima(y, xreg = [ws_share, ws_share², load_gw], seasonal = FALSE)` |
| `reg_arima_fourier` | 5 | `reg_arima` + `fourier(K = 4)` with period 24 |
| **`reg_arima_cal`** (final) | 5 | `reg_arima` + 0/1 dummies `saturday`, `sunday_holiday`, `monday` |

**Inputs (`day_ahead_inputs()`):** `ws_share = fc_wind_solar / fc_load` (SMARD day-ahead), `load_gw = fc_load / 1000`. Holidays = nationwide German public holidays 2023–2027, hard-coded as `DE_HOLIDAYS`.

**Metrics (`score()`):**
- **MAE, RMSE, MAPE** over all 24 × 365 hourly values.
- **Green window:** mean of hours *h, h+1, h+2* for starts *h* = 0…21 (it does not cross midnight).
  - `window_exact`: predicted best start = true best start.
  - `window_pm1`: within ±1 hour.
- **saving_captured** = 100 × (day mean − actual mean in the *predicted* window) / (day mean − actual mean in the *true best* window), averaged over days. `winter_saving` = the same for Dec–Feb.
- **Diebold-Mariano** (step 6): `forecast::dm.test` on **daily** MAE series, h = 1, power = 1, one-sided (H1: final model better).

---

## 5. Claimed results to verify

All of these are on the 365-day test set described in section 4.

| Model | MAE | RMSE | MAPE % | window ±1 h % | saving captured % | winter saving % | Source file |
|---|---|---|---|---|---|---|---|
| reg_arima_cal (final) | **28.8** | 37.3 | 12.8 | 89.9 | 96.0 | 89.2 | `results/06_final_metrics.csv` |
| reg_arima | 29.7 | 38.6 | 13.3 | 89.9 | 95.9 | 88.5 | same |
| reg_arima_fourier | 29.7 | 38.4 | 13.1 | 88.8 | 95.1 | 85.8 | same |
| reg_lm | 30.2 | 39.0 | 12.1 | 85.5 | 94.4 | 84.5 | same |
| mstl_arima | 78.1 | 103.2 | 31.1 | 76.7 | 87.1 | 60.8 | same |
| baseline_latest | 86.5 | 116.3 | 33.1 | 68.2 | 78.3 | 42.0 | same |
| mstl_ets | 86.6 | 113.7 | 34.9 | 74.0 | 85.6 | 57.9 | same |
| baseline_mean28 | 89.2 | 111.7 | 38.3 | 78.6 | 86.2 | 57.4 | same |
| arima_fourier | 94.6 | 119.0 | 37.6 | 67.4 | 78.8 | 33.0 | same |

**Other claims:**
- **Diebold-Mariano** (`results/06_dm_tests.csv`): final vs every baseline and step 4 model p < 1e-60; vs `reg_arima` p = 8.2e-05; vs `reg_lm` p = 0.086 (not significant); vs `reg_arima_fourier` p = 0.014.
- **Interval coverage** of the final model (`results/06_interval_coverage.csv`): 80% range contains 79.5% of actuals, 95% range 92.9%.
- **Bias by day type** (`results/06_by_day_type.csv`), final model: Saturday +25.4, Monday −33.7, public holiday +17.9, Sunday +6.3, Tue–Fri −3.1 g/kWh.
- **App saving** (`results/06_app_saving.csv`): 129 g CO₂ per kWh shifted vs a random time (perfect forecast: 131); 6.7 kg/year for one 1 kWh load per week.
- **Step 2:**
  - Day-ahead wind + solar forecast vs CO₂ intensity: r = −0.89 (R² 0.78); `ws_share` alone: R² 0.85 over all data, 0.94 over the last 8 weeks.
  - Median saving of the best 3-hour window vs the daily mean: 38% (summer 55%, winter 17%).
  - Weekday mean 344 vs weekend 294 g/kWh.
  - ACF: lag 1 = 0.98, lag 24 = 0.69, lag 168 = 0.40.
- **Final fit on the newest 8 weeks** (`05b_final_model.R`): regression with ARIMA(5,1,1) errors. Across 53 weekly refits, the most frequent error orders were (2,1,2) and (2,1,1).

---

## 6. Reproduction

```r
# Working directory: Software/r_analysis
install.packages(c("readr","dplyr","tidyr","purrr","stringr","lubridate","ggplot2","patchwork","forecast"))
source("01_prepare_data.R"); source("02_explore.R"); source("03_baselines.R")
source("04_models.R")        # ~12 min
source("05_regression.R")    # needs results/04_forecasts.csv
source("06_evaluate.R")      # needs results/04_ and 05_forecasts.csv
source("05b_final_model.R")  # fits, saves and uses the final model
```

**Versions used:** R 4.3.3, forecast 8.21.1, dplyr 1.1.4, readr 2.1.5, tidyr 1.3.1, lubridate 1.9.3, ggplot2 3.4.4, patchwork 1.2.0. Other versions of `forecast`/`auto.arima` may pick slightly different ARIMA orders; expect MAE within about ±0.5.

---

## 7. Decision log (what changed and why)

1. **`fable` → `forecast`:** CRAN was not reachable in the analysis environment; `forecast` (available through apt) covers MSTL, Fourier terms, ARIMA and TBATS.
2. **TBATS dropped:** refit every 4 weeks and re-applied daily, its forecasts exploded on 88 of 365 days (up to ~340,000 g/kWh). A daily refit takes ~23 s per fit (~2.5 h per backtest). Reproduce with `RUN_TBATS <- TRUE` in `04_models.R`.
3. **DST fix in step 3:** originally the 28-day mean was NA for 28 days after the spring DST day and those days were silently skipped. Inputs now use the interpolated grid; best-baseline MAE moved from 86.3 to 86.5.
4. **Scoring bug fixed** in `00_helpers.R`: `winter_saving` was computed after `saving_captured` was overwritten by its own mean.
5. **Calendar inputs added after the step 6 evaluation:** the error analysis showed weekday/weekend bias. With d = 0 forced, the model was not significantly better (p = 0.07) and was rejected. See weakness W1.
6. **`reg_arima` preferred over `reg_arima_fourier`:** equal MAE (29.7); simpler model with higher winter saving.

---

## 8. Leakage controls

- **Inputs are SMARD day-ahead forecasts, also in the training history,** never actual wind or solar. The day-ahead wind + solar forecast differs from actuals by 7.1% on average (r = 0.987), so it is a real forecast.
- **Publication timing:**
  - EU Regulation 543/2013 Art. 14(2): the wind and solar day-ahead forecast must be published by 18:00 Brussels time the day before.
  - Art. 6: the day-ahead load forecast must be published two hours before day-ahead gate closure.
- **No actual CO₂ value after 16:00 of day *i−1*** enters a forecast for day *i* (`cutoff_index`).
- **All series share the same start date and hour indexing:** checked, all start 2023-01-01 hour 0.

---

## 9. Checks a reviewer should run (highest value first)

1. **Recompute the target** for a few hours by hand from `Realisierte_Erzeugung` and the factors in section 3; compare with `g_per_kwh`.
2. **Check the cut-off arithmetic:** for one test day, confirm `cutoff_index(i)` points to day *i−1*, 16:00, and that the last 24 of the `H_AHEAD` steps map to hours 00–23 of day *i*.
3. **Check the DST handling** around 29 Mar 2026 and 25 Oct 2026 in `build_grid()`/`flat_series()`.
4. **Recompute MAE** of `reg_arima_cal` and `baseline_latest` directly from `results/05_forecasts.csv` and `results/04_forecasts.csv`.
5. **Recompute `saving_captured`** for a few days by hand.
6. **Confirm the day-ahead inputs are not revised after the fact.** Do SMARD's historical "Prognostizierte Erzeugung Day-Ahead" values equal the values published the day before? This is assumed, not verified.
7. **Re-run `05_regression.R` on a different test year** (e.g. set `TEST_DAYS` and shift the end date to Dec 2024–Dec 2025) to check the results are not specific to one year. See W1.
8. **Check whether the 16:00 cut-off is realistic:** it was inferred from one download (actuals ~1–2 h behind).

---

## 10. Known weaknesses and assumptions (challenge these)

- **W1 – Model selection used the test set.** The final model (calendar inputs) and the choice of `reg_arima` over `reg_arima_fourier` were decided by looking at results on the same 365 test days that are reported. That makes the final numbers slightly optimistic. There is no separate hold-out period. The gain from those choices is small (29.7 → 28.8), so the main conclusion (−67% vs baseline) is not affected, but the exact 28.8 should be read as optimistic by about that margin.
- **W2 – Emission factors** are approximate (efficiency assumptions; "other conventional" = 650 is a guess). Direct emissions only; no upstream, no biomass emissions.
- **W3 – Generation-based, not consumption-based** intensity: imports and exports are ignored. On export-heavy hours the intensity of what is consumed differs.
- **W4 – Forecasting a constructed target:** the inputs (wind + solar share) are partly the same quantities used to compute the target. This is legitimate (they are forecasts, the target is computed from actuals), but it explains the high R². The real-world forecast quality depends on SMARD's wind/solar forecast quality.
- **W5 – Residual autocorrelation:** Ljung-Box is significant at lags 24 and 168 (newest fit), with an ACF spike at lag 24. Daily Fourier terms did not improve forecasts.
- **W6 – Weekday/weekend bias** remains (section 5). Calendar dummies reduce it only slightly, probably because with differenced errors (d = 1) dummies shift hour-to-hour changes, not the level.
- **W7 – Interval coverage at 95%** is 92.9% (slightly too narrow); intervals assume Gaussian errors and ignore the uncertainty of the inputs and of the parameter estimates.
- **W8 – Fourier K** for `arima_fourier` was chosen on the first window only and kept fixed.
- **W9 – Holiday list** covers nationwide holidays only (not regional ones, not 24/31 Dec), and is hard-coded to 2027.
- **W10 – The green-window metric** uses windows inside one calendar day (no 22:00–01:00 window) and assumes a 3-hour, flat-power appliance. The 1 kWh per washing load is an assumption.
- **W11 – Single train-window length** (8 weeks) was not tuned.

---

## 11. File map

```
r_analysis/
  00_helpers.R              shared settings, grid, scoring, inputs, holidays
  01_prepare_data.R         CSVs -> data/processed/smard_hourly.csv + CO2 intensity
  02_explore.R              EDA: cycles, ACF, MSTL, drivers, green-window value
  03_baselines.R            4 simple rules, backtest
  04_models.R               MSTL+ETS, MSTL+ARIMA, ARIMA+Fourier (TBATS off)
  04b_final_model.R         fit/save/reload MSTL+ARIMA, forecast tomorrow
  05_regression.R           regression on day-ahead inputs, 4 variants
  05b_final_model.R         fit/save/reload FINAL model, forecast tomorrow
  06_evaluate.R             comparison, DM tests, coverage, diagnostics, app saving
  extras/smard_api_fetch.R  alternative: SMARD JSON API download (for step 7)
  data/                     16 SMARD CSVs + processed/smard_hourly.csv
  results/                  all metrics and forecasts as CSV
  figures/                  all figures (PNG)
  PROGRESS_time_series.md   plain-language progress report for the professor
  README.md                 step overview
```
