# Time-series progress – Green Hours forecast

**Team:** Group 1 · Home Energy Coach · HIS project, Prof. Andersson, WS 2026/27
**Status:** 8 December 2026 · Steps 1–6 of 7 done · all analysis in R (`Software/r_analysis/`)

---

## The goal

**What are we forecasting?**
Tomorrow's hourly CO₂ intensity of the German grid (24 values in g CO₂/kWh), ready every day at 18:00.
The app uses it to tell users the greenest 3-hour window for laundry, the dishwasher or charging.

**Why a time series?**
CO₂ intensity changes hour by hour with sun, wind and demand, and it has clear daily, weekly and yearly cycles.
That makes it a classic forecasting problem, and it drives the app's main feature (Green Hours).

---

## Step 1 – Data

**What did we do?**
We downloaded almost 4 years of hourly data (Jan 2023 – Dec 2026, about 34,500 hours) from SMARD (Strommarktdaten), the open electricity-market data platform of the Bundesnetzagentur (Federal Network Agency).
It covers actual generation per source, actual load, and SMARD's day-ahead forecasts for wind, solar and load.

**Why was it necessary?**
SMARD publishes no CO₂ series, so we had to build our own target variable.
Two or more years are needed to see the yearly cycle and to test models honestly on a full year.

**How did we do it?**
`01_prepare_data.R` combines 16 yearly CSV files, converts local time to UTC (Coordinated Universal Time), handling the daylight-saving days, and checks for gaps (none).
CO₂ intensity = Σ(generation × emission factor) / total generation, with factors from UBA (Umweltbundesamt, German Environment Agency) fuel data (lignite ≈ 1100, hard coal ≈ 810, gas ≈ 400 g/kWh).

**Is the result plausible?**
Yearly means are 336 → 312 → 304 → 301 g/kWh (2023–2026), with a renewable share of 57% → 61%.
That falls slowly over time and sits in the published range for Germany.

---

## Step 2 – Exploratory analysis

**What did we do?**
We studied trend, seasonal cycles, autocorrelation and the drivers of CO₂ intensity, using MSTL decomposition (Multiple Seasonal-Trend decomposition using Loess), ACF (autocorrelation function) and profile plots (8 figures).

**Why was it necessary?**
These patterns decide which models fit: which seasonal periods to include, and which inputs are worth using.

**What did we find?**
The daily cycle is strongest (cleanest 12–13 h, dirtiest 17–21 h) and the weekly cycle is weaker (weekends about 15% cleaner).
SMARD's day-ahead wind + solar forecast explains 78% of the variation, so it is a strong input for the model.

**Is the green window worth it?**
Yes. Using the best 3-hour window instead of a random time saves a median of 38% CO₂ (55% in summer, 17% in winter).
In winter, though, the best window is often at night (wind), so a fixed "run it at noon" rule is not enough.

---

## Step 3 – Baselines

**What did we do?**
We backtested four simple rules over the last 365 days, each forecasting the next day at 18:00 using only data published by then.
The rules: copy the latest day, copy last week, and the 7-day and 28-day hourly averages.

**Why was it necessary?**
A model is only useful if it beats simple rules. The baselines set the bar for every model that follows.

**How do we measure it?**
Value error: MAE (Mean Absolute Error), RMSE (Root Mean Squared Error) and MAPE (Mean Absolute Percentage Error). App value: how often the forecast finds the true greenest window, and what share of the possible CO₂ saving the user captures.

**What is the result?**
Best rules: MAE 86.5 g/kWh ("copy the latest day") and 86% of the possible saving captured (28-day average).
Spring to autumn are easy (close to 100%), but winter only reaches about 55%. That is where a better model must help.

---

## Step 4 – Statistical models

**What did we do?**
We backtested three classic time-series models that learn the daily (24 h) and weekly (168 h) cycles from the CO₂ series itself, under exactly the same 18:00 next-day setup and 365 test days as the baselines.
The models: MSTL + ETS, MSTL + ARIMA, and ARIMA with Fourier terms (R `forecast` package), each trained on the last 8 weeks.

**Why was it necessary?**
These are the standard models for series with several seasonal cycles. We need to know how far the series' own history can take us before adding outside inputs in Step 5.

**What is the result?**
MSTL + ARIMA is the best: MAE 78.1 g/kWh, **10% better than the best baseline** (86.5). It also captures 87% of the possible CO₂ saving (61% in winter, up from 42% for the best baseline).
MSTL + ETS only ties with the baseline, and ARIMA with Fourier terms is worse (94.6), because a fixed daily shape fits poorly when the midday dip changes with the season.

**What did not work?**
TBATS was unstable on this data: its forecasts exploded on 88 of 365 days, and a daily refit (~23 s per fit, ~2.5 h per backtest) is too slow for a nightly job. We documented it and left it out.
All models still miss sudden weather changes (e.g. a wind front). That is the motivation for Step 5.

**Can we show the model?**
`04b_final_model.R` fits MSTL + ARIMA once on the newest 8 weeks, saves it (`models/mstl_arima_model.rds`), reloads it and forecasts tomorrow with 80%/95% intervals and the green window.

---

## Step 5 – Dynamic regression with SMARD's day-ahead forecasts

**What did we do?**
We gave the model SMARD's day-ahead forecasts as inputs: the forecast share of wind + solar in the load (and the load itself), in a regression with ARIMA errors, trained on the last 8 weeks.
Same 18:00 setup and the same 365 test days as before. All inputs are day-ahead *forecasts* as published, never actual values.

**Why was it necessary?**
Steps 3–4 only look at the CO₂ series' own past, so they cannot see a change in the weather coming. Wind and solar decide most of the CO₂ intensity, and their forecast for tomorrow is public before 18:00.
EU Regulation 543/2013 (Art. 14) requires the wind and solar day-ahead forecast by 18:00 the day before, and the load forecast in the morning, so the inputs are really available in time.

**What is the result?**
MAE drops to **28.8 g/kWh: 67% better than the best baseline (86.5) and 63% better than Step 4 (78.1)**. Users capture 96% of the possible CO₂ saving, **89% in winter** (baseline 42%, Step 4 61%).
The forecast share of wind + solar alone explains 85% of the variation. The ARIMA errors add the rest, e.g. when the grid has been dirtier than the inputs suggest (imports, coal vs gas).

**How do we know it is not too good to be true?**
We checked for leakage: all series are aligned on the same hours, and SMARD's day-ahead wind + solar forecasts really differ from the actual values (7% average error). Day-ahead wind and solar forecasts are simply very accurate.
Adding Fourier terms did not help (29.7 either way). Calendar inputs (Saturday, Sunday/holiday, Monday) did: 29.7 → 28.8, found in the Step 6 evaluation (see below).

**What does the final model look like?**
`05b_final_model.R` fits it once, saves `models/reg_arima_model.rds` and forecasts tomorrow: regression with ARIMA errors on the wind + solar share, load and day type. Going from 20% to 60% wind + solar share lowers CO₂ by about 180 g/kWh.
For 7 Dec it found the green window in the evening (21–24 h, when wind picks up), where the Step 4 model, without inputs, had picked midday.

---

## Step 6 – Evaluation

**What did we do?**
We compared all 8 models on the same 365 test days and checked the final model from every side: significance tests, forecast-range calibration, errors by hour, month and day type, residual checks, worst days, and the saving for app users.

**Why was it necessary?**
A low average error is not enough for the report. We need to show the improvement is statistically real, that the uncertainty ranges shown to users are honest, and where the model still fails.

**Is the improvement real?**
Yes. Diebold-Mariano tests on the daily errors give p < 10⁻⁶⁰ against every baseline and Step 4 model; the final model is better on 93–96% of days.
Against the same model without calendar inputs, the gain is small but significant (28.8 vs 29.7, p < 0.001).

**Are the forecast ranges honest?**
Mostly. The 80% range contains the actual value 79.5% of the time (well calibrated); the 95% range 92.9% (slightly too narrow).
Coverage is similar in all seasons and at all hours of the day.

**Where does it still fail?**
The error stays flat over the forecast day (about 25–35 g/kWh), where Step 4 models get much worse at night. The weakest days are **Saturdays and public holidays** (forecast too high by ~25 g/kWh) and **Mondays** (too low by ~34), because the model carries the previous day's state forward.
Calendar inputs reduced this but did not remove it. The worst days are *not* caused by SMARD's wind forecast being wrong (correlation 0.06). The residuals still have a small 24-hour pattern (Ljung-Box significant).

**What does it mean for app users?**
Running a 3-hour appliance in the forecast window saves **129 g CO₂ per kWh** compared with a random time; perfect knowledge would save 131. With one 1 kWh washing load per week that is about **6.7 kg CO₂ per year**, per household and per habit.

---

## Next steps

**Possible improvements (future work):** a separate weekend/holiday error model, and a longer training window for rare situations.
**Step 7 – Integration:** the forecast runs as a nightly R job and is served to the FastAPI backend through plumber, an R package that turns R functions into a REST API (Representational State Transfer Application Programming Interface).

---

## Glossary

| Abbreviation | Full form | Meaning in this project |
|---|---|---|
| CO₂ | Carbon dioxide | The greenhouse gas we measure |
| g CO₂/kWh | Grams of CO₂ per kilowatt-hour | CO₂ intensity: how "dirty" one unit of electricity is |
| MWh | Megawatt-hour (1,000 kWh) | Unit of SMARD's hourly generation and load data |
| SMARD | Strommarktdaten (electricity market data) | Open data platform of the Bundesnetzagentur; our data source |
| UBA | Umweltbundesamt (German Environment Agency) | Source of the fuel emission factors |
| UTC | Coordinated Universal Time | Time standard without daylight saving; used internally |
| Residual load | Load minus wind and solar generation | The demand fossil plants must cover; strongly linked to CO₂ |
| Day-ahead forecast | Forecast published the day before | SMARD's wind, solar and load forecasts; known at 18:00 |
| ACF | Autocorrelation function | How strongly the series correlates with its own past values |
| MSTL | Multiple Seasonal-Trend decomposition using Loess | Splits the series into trend, daily cycle, weekly cycle and remainder |
| Loess | Locally estimated scatterplot smoothing | The smoothing method inside MSTL |
| Baseline | Simple reference rule | E.g. "copy yesterday"; every model must beat it |
| Backtest | Rolling-origin evaluation | Simulating past forecasts day by day using only data available then |
| MAE | Mean Absolute Error | Average size of the error, in g/kWh |
| RMSE | Root Mean Squared Error | Like MAE, but large errors count more |
| MAPE | Mean Absolute Percentage Error | Average error as a % of the actual value |
| ETS | Error, Trend, Seasonal (exponential smoothing) | Model family that weights recent values more |
| ARIMA | AutoRegressive Integrated Moving Average | Classic model based on past values and past errors |
| Fourier terms | Sine and cosine pairs | Represent the 24 h and 168 h (weekly) cycles inside a regression or ARIMA model |
| TBATS | Trigonometric seasonality, Box-Cox transformation, ARMA errors, Trend and Seasonal components | Model built for several seasonal cycles at once |
| Dynamic regression | Regression with ARIMA errors | Uses outside inputs (e.g. wind forecast) plus time-series structure |
| Diebold-Mariano test | Test comparing two forecasts | Checks whether one model's errors are significantly smaller than another's |
| p-value | Probability under "no difference" | Below 0.05: the difference is very unlikely to be chance |
| Interval coverage | Share of actual values inside the forecast range | An honest 80% range contains the actual value about 80% of the time |
| Ljung-Box test | Test for leftover autocorrelation | Checks whether the residuals still contain a pattern the model missed |
| Calendar inputs (dummies) | 0/1 variables for the day type | Saturday, Sunday/public holiday, Monday; known in advance |
| API | Application Programming Interface | How the app and backend exchange data |
| REST | Representational State Transfer | Style of web API used by our backend |
| plumber | R package | Turns R functions into a REST API |
| FastAPI | Python web framework | Our backend API |
