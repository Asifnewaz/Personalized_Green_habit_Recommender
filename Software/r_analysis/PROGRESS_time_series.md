# Time-series progress – Green Hours forecast

**Team:** Group 1 · Home Energy Coach · HIS project, Prof. Andersson, WS 2026/27
**Status:** 7 December 2026 · Steps 1–3 of 7 done · all analysis in R (`Software/r_analysis/`)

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
We downloaded almost 4 years of hourly data (Jan 2023 – Dec 2026, about 34,500 hours) from SMARD, the Bundesnetzagentur's open data platform.
It covers actual generation per source, actual load, and SMARD's day-ahead forecasts for wind, solar and load.

**Why was it necessary?**
SMARD publishes no CO₂ series, so we had to build our own target variable.
Two or more years are needed to see the yearly cycle and to test models honestly on a full year.

**How did we do it?**
`01_prepare_data.R` combines 16 yearly CSV files, converts local time to UTC (handling the daylight-saving days) and checks for gaps (none).
CO₂ intensity = Σ(generation × emission factor) / total generation, with factors from UBA fuel data (lignite ≈ 1100, hard coal ≈ 810, gas ≈ 400 g/kWh).

**Is the result plausible?**
Yearly means are 336 → 312 → 304 → 301 g/kWh (2023–2026), with a renewable share of 57% → 61%.
That falls slowly over time and sits in the published range for Germany.

---

## Step 2 – Exploratory analysis

**What did we do?**
We studied trend, seasonal cycles, autocorrelation and the drivers of CO₂ intensity, using MSTL decomposition, ACF and profile plots (8 figures).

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
Value error: MAE, RMSE, MAPE. App value: how often the forecast finds the true greenest window, and what share of the possible CO₂ saving the user captures.

**What is the result?**
Best rules: MAE 86 g/kWh ("copy the latest day") and 86% of the possible saving captured (28-day average).
Spring to autumn are easy (close to 100%), but winter only reaches about 55%. That is where a better model must help.

---

## Next steps

**Step 4 – Statistical models:** MSTL + ETS, ARIMA with daily and weekly Fourier terms, and TBATS (R `forecast` package), backtested exactly like the baselines.
**Step 5 – Dynamic regression:** ARIMA errors plus SMARD's day-ahead wind, solar and load forecasts as inputs. We expect this to be the best model.
**Steps 6–7 – Evaluation and integration:** a full backtest comparison, then the forecast runs as a nightly R job, served through plumber to the FastAPI backend.
