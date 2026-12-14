# Independent review of the Green Hours time-series forecasting analysis

**Review date:** 8 December 2026  
**Project:** M.Sc. High Integrity Systems, Frankfurt UAS  
**Scope:** `Software/r_analysis/` — `AUDIT_GUIDE.md`, `PROGRESS_time_series.md`, scripts 00–06 including 04b/05b, raw data and saved results.  
**Purpose:** Independent error-finding review, not confirmation of the submitted analysis. File references below are relative to `Software/r_analysis/` and refer to the files as reviewed.

## Verdict

The main numerical result is credible **for the supplied historical data and constructed target**: I reproduced MAE **28.8 versus 86.5 g/kWh**, and the final model’s reported coverage and savings metrics. However, the work does not establish a fully verified real-time forecast, an independently validated advantage from calendar inputs, or actual household emissions reductions. I also found a substantive Fourier-model implementation error and several overstated interpretations.

## Review and reproduction method

I ran scripts 01–06, 04b and 05b in a temporary copy. The submitted analysis files and outputs were unchanged by the review.

Installed versions used for reproduction:

| Component | Version |
|---|---|
| R | 4.6.2 |
| forecast | 9.0.2 |
| dplyr | 1.2.1 |
| readr | 2.2.0 |
| tidyr | 1.3.2 |
| lubridate | 1.9.5 |
| ggplot2 | 4.0.5 |
| patchwork | 1.3.2 |

I also recomputed metrics from the submitted forecast CSVs, checked time-index arithmetic and DST handling, tested the weekly Fourier phase directly, checked daily loss dependence, and consulted primary SMARD, EU and UBA sources.

**Important distinction:** recalculating metrics from submitted forecasts and refitting models under newer package versions are different reproduction checks. Results below distinguish these.

## Findings

“Confirmed” refers to a demonstrated code or interpretation problem. F3 is an unresolved availability issue, **not demonstrated leakage**.

| ID | Severity | What is wrong | Evidence | Suggested fix |
|---|---|---|---|---|
| F1 | **critical** | **Confirmed:** the reported household CO₂ savings are not established avoided emissions. The calculation compares average generation intensities; it does not estimate the generation displaced by shifting demand. | `06_evaluate.R:223–235`; `PROGRESS_time_series.md:143`. The computed 128.659 g/kWh is an accounting-intensity difference. | Describe it as an estimated reduction in attributed emissions under the stated accounting assumptions. Actual avoided-emissions claims require a marginal-emissions/counterfactual analysis. |
| F2 | **major** | **Confirmed:** model selection and significance claims reuse the evaluation period. The claim that optimism is approximately bounded by the 0.9 MAE calendar gain is unsupported. | `AUDIT_GUIDE.md:168,199`; `PROGRESS_time_series.md:132`. Also, final versus plain regression has **p = 0.0855**, so superiority over that simpler model is not established by the project’s own test. | Call this a development backtest; freeze the specification and evaluate an untouched period. Report the plain-regression comparison prominently. |
| F3 | **major** | **Possible issue, needs checking:** historical data availability is unverified for both forecasts and actuals. Different forecast/actual values do not prove that the historical forecast existed at the required origin. | `AUDIT_GUIDE.md:191,193` explicitly acknowledges missing vintage and latency checks; `PROGRESS_time_series.md:102–113` presents availability/leakage checks more conclusively. | Archive issue-time snapshots, including actual-data revisions and receipt times. Until then, qualify results as conditional on historical values matching the 18:00 information set. |
| F4 | **major** | **Confirmed:** weekly Fourier phases reset with each rolling window while previously fitted coefficients are reused. The weekly terms consequently change their weekday meaning between refits. | `04_models.R:55–57,93–99`. For the same physical hour, `S1-168` changes from **0.8046 to 0.0374**. In a controlled rerun of the second test day, preserving phase changed predictions by **67.8 g/kWh on average**, reducing that day’s MAE from 317.2 to 249.4. | Generate Fourier regressors once on a common absolute index and subset training/future rows. Re-evaluate the comparator before explaining its poor performance. This does not affect the final calendar model. |
| F5 | **major** | **Confirmed:** demonstration/deployment scripts do not implement the evaluated forecast origin or refit policy. | `05b_final_model.R:30–51`; `04b_final_model.R:32–48`. Both reproduced fits train through **6 Dec 2026 22:00**, whereas the backtest cuts off at 16:00. Step 5b also re-estimates each invocation, unlike weekly backtest refits. | Accept an explicit forecast origin, apply the shared cut-off, and match the production refit schedule to the backtest. Label the existing December 7 example as a later-origin demonstration. |
| F6 | **major** | **Confirmed:** daily aggregation does not eliminate dependence between loss differences. `dm.test(h=1)` estimates variance using lag zero only. | `06_evaluate.R:62–68`. Final-minus-mean28 daily loss differences have lag-1 ACF **0.426**, Ljung–Box(7) p < 10⁻¹⁵. A 14-lag Bartlett HAC sensitivity calculation changes final-versus-latest p from about **2×10⁻⁷⁰ to 4×10⁻⁵¹**. | Use a justified HAC loss-difference test or block bootstrap. The large baseline advantage survives this sensitivity check, but the quoted extreme p-values are not robust. |
| F7 | **major** | **Confirmed:** “random time” does not match the permitted three-hour-window decision space. | `00_helpers.R:94,111–115`; `06_evaluate.R:226`. The comparator is the mean of 24 hourly intensities. Uniformly choosing among the **22 valid three-hour starts** instead gives **122.954**, rather than **128.659 g/kWh** saving: approximately **6.4 rather than 6.7 kg/year**. | Specify the comparator explicitly. Use the mean of valid window means for a uniformly random valid start, or use an observed appliance schedule. |
| F8 | **major** | **Confirmed:** a near-zero correlation does not establish that wind/solar forecast errors do not cause the worst days. The diagnostic also allows hourly signed errors to cancel. | `06_evaluate.R:195,200–203`; `PROGRESS_time_series.md:140`. The reported **r = 0.060** is reproducible, but relates model MAE to absolute *daily net percentage error*, not hourly forecast-error magnitude or causal attribution. | Replace the causal statement with the measured association. Investigate individual worst days and hourly signed/absolute errors. |
| F9 | **minor** | **Confirmed:** the residual Ljung–Box degrees-of-freedom adjustment retained an outdated subtraction after adding calendar regressors. | `06_evaluate.R:161–162`: `length(coef)-3` gives **9**, although the latest ARIMA(5,1,1) has **6 ARMA parameters**. Using 6 gives p ≈ **1.32×10⁻⁵** at lag 24 and **0.00684** at lag 168. | Use the appropriate model degrees of freedom rather than a hard-coded subtraction. The conclusion of residual autocorrelation remains. |
| F10 | **minor** | **Confirmed:** several smaller report statements are inaccurate or inadequately defined. | `PROGRESS_time_series.md:90`: 23 seconds per fit is confused with a 2.5-hour annual backtest when judging nightly feasibility. Line 125 says **8 models**, but there are **9**. Line 131 says **93–96%** of days, but MSTL+ETS is **92%**. The “7% average error” is **WAPE 7.06%**, whereas hourly MAPE is **9.21%**. | Correct the counts, runtime comparison and error-measure label. Retain the separate, unverified TBATS instability claim as such. |

For F1, the distinction between average accounting emissions and marginal emissions caused by changes in demand is substantive, not terminology alone. See the [GHG Protocol electricity-project guidance](https://ghgprotocol.org/sites/default/files/standards_supporting/Guidelines%20for%20Grid-Connected%20Electricity%20Projects.pdf).

For F3, the publication deadline itself is supported: [Regulation 543/2013, Article 14](https://eur-lex.europa.eu/legal-content/EN/TXT/?uri=CELEX%3A32013R0543) specifies 18:00, and [SMARD distinguishes day-ahead and intraday products](https://www.smard.de/page/en/wiki-article/6080/206318/forecast-data). Neither establishes the vintage of these particular downloaded historical values.

## Claims checked

| Claim | What I checked | Result |
|---|---|---|
| Processed data and timestamp conversion | Re-ran preparation from all 16 raw files, including its local-label validation | **Reproduced byte-for-byte:** SHA-256 begins `44be0404899eceee`; 34,488 rows, 34,463 actual intensity values, no historical gaps |
| Target formula | Recomputed from component generation; checked raw-data regeneration | **Reproduced.** Maximum numerical discrepancy ≈ 2.3×10⁻¹³ g/kWh |
| Yearly means and renewable shares | Re-ran generation-weighted summaries | **Reproduced:** 336/312/304/301 g/kWh and 56.7/60.0/60.2/60.7% |
| Backtest cut-off and horizon | Checked indexing for first target, 5 Dec 2025 | **Reproduced:** last actual is 4 Dec 16:00; steps 8–31 map to tomorrow’s 00–23 |
| Window and refit schedule | Inspected training slices and refit conditions | **Verified:** 1,344 grid observations; MSTL daily; ARIMA parameters re-estimated every seventh scored day |
| Test dates and model alignment | Checked forecast keys, counts and duplicates | **Reproduced:** every model has 8,760 rows, 365 identical target days, no duplicate date/hour keys |
| DST handling | Checked March 29 and October 25 raw rows, grids and forecasts | **Verified:** 23/25 raw hours; spring day excluded; autumn 02:00 averaged to **87.7711**. No backtest cut-off-crossing interpolation found |
| All section-5 model metrics | Recomputed scores from submitted forecast CSVs | **Reproduced at reported precision**, including MAE **28.76122** and **86.49004** |
| Final model refit | Re-ran regression backtest | **Reproduced at reported precision:** 28.8 MAE, 37.3 RMSE, 12.8% MAPE, 89.9% window ±1, 96.0% saving, 89.2% winter saving |
| Intervals and day-type bias | Re-ran step 6 | **Reproduced:** coverage 79.5%/92.9%; all reported day-type biases |
| DM calculations | Recomputed tests from saved daily losses | **Reproduced**, subject to F2/F6 |
| App accounting metric | Recomputed daily selected-window differences | **Reproduced:** 128.659 versus perfect 130.802 g/kWh; interpretation needs F1/F7 |
| EDA | Re-ran step 2 and separately checked share correlations | **Reproduced:** reported correlations, 38%/55%/17% median savings, weekday/weekend means; share R² **0.8503**, latest eight weeks **0.9363** |
| Latest fitted model and demonstrations | Re-ran 04b/05b | **Reproduced:** ARIMA(5,1,1), both tomorrow CSVs, final window 21:00–24:00; subject to F5 |
| Historical vintages, recurring publication latency | Looked for issue-time evidence | **Could not check** from supplied files |
| TBATS’s 88 explosive days; distribution of orders across 53 refits | Inspected supplied code/results | **Not independently reproduced:** TBATS is disabled; the historical order distribution is not saved |

### Differences when refitting with newer packages

Full refitting was **not numerically identical throughout**:

- `arima_fourier`: MAE **94.4 versus 94.6**, exact window **28.5% versus 29.0%**, ±1 window **67.1% versus 67.4%**, summer MAE **82 versus 83**.
- `reg_arima_fourier`: winter saving **85.5% versus 85.8%**.
- Some DM statistics/p-values changed slightly. Final-model hourly predictions differed by at most **0.1024 g/kWh**, without changing its reported rounded metrics.

These differences are consistent with the guide’s version warning. They are separate from the confirmed Fourier phase defect, which exists in the submitted implementation.

### Green-window arithmetic examples

| Date | Daily mean | Actual intensity in predicted window | Best possible window | Saving captured |
|---|---:|---:|---:|---:|
| 2025-12-05 | 539.8418 | 429.4002 | 429.4002 | 100% |
| 2026-06-15 | 162.5284 | 71.2148 | 67.5626 | 96.154% |
| 2026-10-25 | 82.9481 | 65.8832 | 65.8832 | 100% |

For June 15:

```text
(162.5284 − 71.2148) / (162.5284 − 67.5626) × 100 = 96.154%
```

## Emission factors and target construction

The weighted-average formula is dimensionally correct. For 1 Jan 2023 00:00:

```text
(3859.25×1100 + 2067.5×810 + 1593.75×400 + 1880×650) / 49274.25
= 157.878608 g/kWh
```

The fossil factors are reasonable approximations. UBA’s 2026 report supplies comparable electricity-related factors of **1,119/860/394** for lignite/coal/gas, and fuel factors of **407/338/202 g/kWh**; these support the approximate magnitude but not exact project coefficients. Its accounting boundary must be matched before substituting factors or comparing national averages. See [UBA, Tables 4–5 and methodology](https://www.umweltbundesamt.de/system/files/medien/11850/publikationen/2026-03/16_2026_CC.pdf).

Zero biomass is a **biogenic-carbon accounting convention**, not zero physical stack emissions. Excluding pumped-storage output is defensible for the explicitly defined primary-generation target; it does not resolve storage accounting for electricity consumed by households.

## Assessment of the guide’s known weaknesses

| Known weakness | Assessment |
|---|---|
| **W1: test-set selection** | **Major.** Optimism cannot be quantified from the observed 0.9 MAE gain alone. |
| **W2: emission factors** | **Major for absolute carbon claims.** Acceptable for a clearly labelled proxy; cite exact sources, distinguish assumptions and test sensitivity. |
| **W3: generation versus consumption** | **Major for app interpretation**, not an error against the declared generation target. Import-heavy hours matter too. |
| **W4: constructed target/shared drivers** | **Not inherently an error or leakage.** Forecast versus actual inputs is a legitimate predictive setup, conditional on vintages. |
| **W5: residual autocorrelation** | **Material diagnostic limitation**, especially for uncertainty; it does not invalidate observed point-forecast scores. F9 corrects the test without changing its conclusion. |
| **W6: calendar bias** | **Major for affected days.** The proposed explanation is misleading: regression coefficients still describe level effects in `y = Xβ + ARIMA error`; differencing does not turn them into exclusively change effects. |
| **W7: interval coverage** | **Material.** A 95% interval misses 7.1% rather than 5%—about **42% more misses than nominal**. Marginal coverage does not establish conditional calibration or simultaneous daily coverage. |
| **W8: fixed Fourier K** | **Minor by itself:** selecting it only on initial training data avoids test tuning. F4 is the substantive implementation defect. |
| **W9: holidays** | **Minor within this test period**, but operational maintenance is required beyond 2027. |
| **W10: appliance/window assumptions** | **Major for translating scores into user benefit.** Also, normalized DST slots are not literal elapsed-hour windows. See F1/F7. |
| **W11: eight-week window** | **Minor sensitivity limitation**, not automatically bad design. Tuning it on the existing test set would make W1 worse. |

The baselines themselves are correctly implemented and fair as **history-only references**. However, plain regression already reaches **30.2 MAE**: most of the headline improvement comes from supplying day-ahead predictors, not demonstrated necessity of ARIMA errors.

## Five improvements, ordered by value for effort

1. **Correct the report’s claims now:** qualify real-time availability, disclose test selection, present plain regression, and distinguish accounting savings from avoided emissions.
2. **Fix the Fourier phase and unify forecast origins/refit policies** between backtest and deployment scripts.
3. **Archive timestamped input snapshots** and validate the 16:00 actual-data assumption through prospective daily runs.
4. **Freeze the model and evaluate an untouched period**, retaining plain regression and calendar-free ARIMA as comparators.
5. **Repair inference and decision evaluation:** HAC/block-bootstrap comparisons, corrected residual degrees of freedom, conditional coverage checks, and an explicitly defined random-window/appliance comparator.

## Notes for another reviewer or AI

- Treat this review as evidence to check, not as authority. Finding IDs distinguish confirmed defects from unresolved availability assumptions.
- The full-year corrected Fourier backtest was **not** run. F4’s numerical correction is a controlled second-day experiment; it does not establish the corrected model’s full-year ranking.
- F6’s HAC p-values are sensitivity calculations using a Bartlett long-run variance estimate and normal reference distribution, not a claim that one bandwidth is uniquely correct.
- No separate untouched test-year evaluation or prospective data-vintage audit was performed.
- Temporary reproduction artifacts were created under `/tmp/green-audit/`, with logs `/tmp/green-audit-run.log`, `/tmp/green-audit-check.log`, `/tmp/green-phase.log` and `/tmp/green-extra.log`. These local temporary files are **not included in this standalone report** and may not persist. All principal findings and numerical evidence needed to understand the review are included above.
