# =============================================================================
# Step 6 – Time series: final evaluation
# Puts all models from steps 3–5 side by side on the same 365 test days and
# checks the final model (reg_arima) from every angle the report needs:
#   1. One comparison table: accuracy + green-window value, overall and per season
#   2. Is the improvement real? Diebold-Mariano tests (daily errors)
#   3. Are the 80% / 95% ranges honest? Interval coverage of the final model
#   4. Where are the errors? By hour of the day and by month
#   5. Does the model miss a pattern? Residual checks (Ljung-Box) on the final fit
#   6. Worst days: when and why the final model is far off
#   7. What it means for the app: CO2 saved per kWh shifted, and per washing load
#
# Needs: data/processed/smard_hourly.csv, 00_helpers.R,
#        results/04_forecasts.csv, results/05_forecasts.csv
# Runtime: about 2 minutes (re-runs the final model's backtest to get its intervals)
# Output: results/06_*.csv, figures/06_*.png
# =============================================================================

pkgs <- c("readr", "dplyr", "tidyr", "lubridate", "ggplot2", "patchwork", "forecast")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, \(p) suppressPackageStartupMessages(library(p, character.only = TRUE))))
source("00_helpers.R")
dir.create("figures", showWarnings = FALSE); dir.create("results", showWarnings = FALSE)
theme_set(theme_minimal(base_size = 11))
options(width = 150)

FINAL       <- "reg_arima_cal"
TRAIN_HOURS <- 24 * 7 * 8
ARIMA_REFIT <- 7
KWH_PER_LOAD <- 1.0      # a typical 40 °C washing-machine load uses about 1 kWh (assumption)

labels <- c(baseline_latest = "Baseline: copy latest day", baseline_mean28 = "Baseline: 28-day average",
            arima_fourier = "ARIMA + Fourier", mstl_ets = "MSTL + ETS", mstl_arima = "MSTL + ARIMA",
            reg_lm = "Regression (no ARIMA)", reg_arima_fourier = "Regression + ARIMA + Fourier",
            reg_arima = "Regression + ARIMA errors",
            reg_arima_cal = "Regression + ARIMA errors + calendar (final)")
group_of <- c(baseline_latest = "Step 3: baseline", baseline_mean28 = "Step 3: baseline",
              arima_fourier = "Step 4: own history", mstl_ets = "Step 4: own history",
              mstl_arima = "Step 4: own history", reg_lm = "Step 5: + day-ahead inputs",
              reg_arima_fourier = "Step 5: + day-ahead inputs", reg_arima = "Step 5: + day-ahead inputs",
              reg_arima_cal = "Step 5: + day-ahead inputs")

# ---- 1. All forecasts, one table ----------------------------------------------------------
fc <- bind_rows(read_csv("results/04_forecasts.csv", show_col_types = FALSE),
                read_csv("results/05_forecasts.csv", show_col_types = FALSE))
stopifnot(n_distinct(count(fc, method)$n) == 1)          # every model has the same test days
s <- score(fc)

final_table <- s$metrics |>
  left_join(s$by_season |> rename_with(\(x) paste0("MAE_", x), -method), by = "method") |>
  mutate(step = group_of[method], model = labels[method]) |>
  select(step, model, method, everything())
cat("=== 1. All models,", n_distinct(fc$date), "test days (",
    format(min(fc$date)), "to", format(max(fc$date)), ") ===\n")
print(as.data.frame(final_table |> select(-method)), row.names = FALSE)
write_csv(final_table, "results/06_final_metrics.csv")

# ---- 2. Diebold-Mariano tests ---------------------------------------------------------------
# H0: both models are equally accurate. Loss = daily mean absolute error.
# Daily losses (not hourly) because hourly errors within a day are strongly correlated.
daily_mae <- fc |>
  group_by(method, date) |>
  summarise(mae = mean(abs(forecast - actual)), .groups = "drop") |>
  pivot_wider(names_from = method, values_from = mae)

dm <- lapply(setdiff(names(labels), FINAL), \(m) {
  t <- dm.test(daily_mae[[FINAL]], daily_mae[[m]], h = 1, power = 1, alternative = "less")
  tibble(final = FINAL, compared_with = m,
         mae_final = round(mean(daily_mae[[FINAL]]), 1), mae_other = round(mean(daily_mae[[m]]), 1),
         DM_statistic = round(unname(t$statistic), 2), p_value = signif(t$p.value, 3),
         final_better_on_days = paste0(round(100 * mean(daily_mae[[FINAL]] < daily_mae[[m]])), "%"))
}) |> bind_rows()
cat("\n=== 2. Diebold-Mariano: is", FINAL, "significantly more accurate? (one-sided, H1: final better) ===\n")
print(as.data.frame(dm), row.names = FALSE)
write_csv(dm, "results/06_dm_tests.csv")

# ---- 3. Interval coverage (re-run the final model's backtest with intervals) ---------------
d <- read_csv("data/processed/smard_hourly.csv", show_col_types = FALSE)
g <- build_grid(d); Y <- g$Y; dates <- g$dates
y_all <- flat_series(Y); X_all <- day_ahead_inputs(d, calendar = TRUE)
targets <- test_targets(Y)

iv <- list(); fit <- NULL
for (n in seq_along(targets)) {
  i <- targets[n]; end <- cutoff_index(i)
  tr <- (end - TRAIN_HOURS + 1):end; fu <- (end + 1):(end + H_AHEAD)
  if (is.null(fit) || (n - 1) %% ARIMA_REFIT == 0)
    fit <- auto.arima(y_all[tr], xreg = X_all[tr, ], seasonal = FALSE)
  f <- forecast(Arima(y_all[tr], model = fit, xreg = X_all[tr, ]),
                xreg = X_all[fu, ], level = c(80, 95))
  last24 <- (H_AHEAD - 23):H_AHEAD
  iv[[n]] <- tibble(date = dates[i], hour = 0:23, actual = Y[i, ],
                    forecast = pmax(as.numeric(f$mean)[last24], 0),
                    lo80 = f$lower[last24, 1], hi80 = f$upper[last24, 1],
                    lo95 = f$lower[last24, 2], hi95 = f$upper[last24, 2])
}
iv <- bind_rows(iv)
check <- fc |> filter(method == FINAL) |> select(date, hour, f05 = forecast) |>
  inner_join(iv, by = c("date", "hour"))
stopifnot(max(abs(check$f05 - check$forecast)) < 1e-6)   # same forecasts as step 5

coverage <- iv |>
  mutate(season = season_of(date)) |>
  group_by(season) |>
  summarise(in80 = 100 * mean(actual >= lo80 & actual <= hi80),
            in95 = 100 * mean(actual >= lo95 & actual <= hi95),
            width80 = mean(hi80 - lo80), .groups = "drop") |>
  bind_rows(iv |> summarise(season = factor("All year", levels = c(levels(season_of(Sys.Date())), "All year")),
                            in80 = 100 * mean(actual >= lo80 & actual <= hi80),
                            in95 = 100 * mean(actual >= lo95 & actual <= hi95),
                            width80 = mean(hi80 - lo80))) |>
  mutate(across(where(is.numeric), \(x) round(x, 1)))
cat("\n=== 3. Interval coverage of", FINAL, "(should be close to 80% and 95%) ===\n")
print(as.data.frame(coverage), row.names = FALSE)
write_csv(coverage, "results/06_interval_coverage.csv")

p3 <- iv |>
  group_by(hour) |>
  summarise(`80% range` = 100 * mean(actual >= lo80 & actual <= hi80),
            `95% range` = 100 * mean(actual >= lo95 & actual <= hi95), .groups = "drop") |>
  pivot_longer(-hour, names_to = "range", values_to = "coverage") |>
  ggplot(aes(hour, coverage, colour = range)) +
  geom_hline(yintercept = c(80, 95), linetype = "dashed", colour = "grey55") +
  geom_line(linewidth = 1) + geom_point(size = 1.4) +
  scale_colour_manual(values = c(`80% range` = "#40916C", `95% range` = "#1B4332")) +
  scale_x_continuous(breaks = seq(0, 23, 3)) +
  labs(title = "Are the forecast ranges honest? Share of actual values inside the range",
       subtitle = "Dashed lines: the promised 80% and 95%. Below the line = ranges too narrow.",
       x = "Hour of the forecast day", y = "% of hours inside the range", colour = NULL)
ggsave("figures/06_3_interval_coverage.png", p3, width = 9, height = 4, dpi = 150, bg = "white")

# ---- 4. Error by hour and by month --------------------------------------------------------
show <- c("baseline_latest", "mstl_arima", FINAL)
cols <- setNames(c("#93A89D", "#1B4332", "#40916C"), labels[show])

p4a <- fc |> filter(method %in% show) |>
  group_by(model = labels[method], hour) |>
  summarise(MAE = mean(abs(forecast - actual)), .groups = "drop") |>
  ggplot(aes(hour, MAE, colour = model)) + geom_line(linewidth = 1) +
  scale_colour_manual(values = cols) + scale_x_continuous(breaks = seq(0, 23, 3)) +
  labs(title = "By hour of the forecast day", x = "Hour", y = "MAE (g/kWh)", colour = NULL)
p4b <- fc |> filter(method %in% show) |>
  mutate(month = floor_date(date, "month")) |>
  group_by(model = labels[method], month) |>
  summarise(MAE = mean(abs(forecast - actual)), .groups = "drop") |>
  ggplot(aes(month, MAE, colour = model)) + geom_line(linewidth = 1) +
  scale_colour_manual(values = cols) + scale_x_date(date_labels = "%b %y") +
  labs(title = "By month", x = NULL, y = "MAE (g/kWh)", colour = NULL)
p4 <- (p4a / p4b) + plot_layout(guides = "collect") &
  guides(colour = guide_legend(nrow = 2)) &
  theme(legend.position = "bottom")
ggsave("figures/06_4_error_by_hour_and_month.png", p4 + plot_annotation(
  title = "Where are the errors? Final model vs step 4 vs baseline"),
  width = 9, height = 7, dpi = 150, bg = "white")

# ---- 5. Residual checks on the newest fit ------------------------------------------------
end <- length(y_all); tr <- (end - TRAIN_HOURS + 1):end
final_fit <- auto.arima(y_all[tr], xreg = X_all[tr, ], seasonal = FALSE)
res <- residuals(final_fit)
lb24  <- Box.test(res, lag = 24,  type = "Ljung-Box", fitdf = length(final_fit$coef) - 3)
lb168 <- Box.test(res, lag = 168, type = "Ljung-Box", fitdf = length(final_fit$coef) - 3)
cat("\n=== 5. Residuals of the newest fit (", as.character(final_fit), ") ===\n", sep = "")
cat(sprintf("Ljung-Box lag 24:  Q = %.1f, p = %.3g | lag 168: Q = %.1f, p = %.3g\n",
            lb24$statistic, lb24$p.value, lb168$statistic, lb168$p.value))
cat(sprintf("Residual sd: %.1f g/kWh (1-step-ahead), mean %.2f\n", sd(res), mean(res)))

ac <- acf(res, lag.max = 72, plot = FALSE)
p5 <- (ggplot(tibble(t = seq_along(res), r = as.numeric(res)), aes(t, r)) +
         geom_line(colour = "#40916C", linewidth = 0.3) +
         labs(title = "Residuals over the last 8 weeks", x = "Hour", y = "g/kWh")) /
  (ggplot(tibble(lag = as.numeric(ac$lag)[-1], acf = as.numeric(ac$acf)[-1]), aes(lag, acf)) +
     geom_hline(yintercept = c(-1, 1) * 1.96 / sqrt(length(res)), linetype = "dashed", colour = "grey50") +
     geom_segment(aes(xend = lag, yend = 0), colour = "#40916C") +
     scale_x_continuous(breaks = c(0, 24, 48, 72)) +
     labs(title = "Autocorrelation of the residuals", x = "Lag (hours)", y = "ACF")) |
  (ggplot(tibble(r = as.numeric(res)), aes(r)) +
     geom_histogram(bins = 40, fill = "#40916C", alpha = 0.7) +
     labs(title = "Distribution", x = "g/kWh", y = NULL))
ggsave("figures/06_5_residual_checks.png",
       p5 + plot_annotation(title = paste("Residual checks of the final model:", as.character(final_fit))),
       width = 9, height = 6, dpi = 150, bg = "white")

# ---- 6. Worst days -------------------------------------------------------------------------
worst <- iv |>
  group_by(date) |>
  summarise(MAE = round(mean(abs(forecast - actual))),
            bias = round(mean(forecast - actual)),
            actual_mean = round(mean(actual)), .groups = "drop") |>
  slice_max(MAE, n = 5)
inputs_err <- d |>
  filter(!is.na(wind_onshore)) |>
  mutate(act_ws = wind_onshore + wind_offshore + solar) |>
  group_by(date = date_local) |>
  summarise(ws_forecast_error_pct = round(100 * mean(fc_wind_solar - act_ws) / mean(act_ws)), .groups = "drop")
worst <- left_join(worst, inputs_err, by = "date")
cat("\n=== 6. Five worst days of the final model ===\n")
cat("bias > 0: forecast too high | ws_forecast_error_pct: how far SMARD's wind+solar forecast was off that day\n")
print(as.data.frame(worst), row.names = FALSE)
all_days <- iv |> group_by(date) |> summarise(MAE = mean(abs(forecast - actual)), .groups = "drop") |>
  left_join(inputs_err, by = "date")
cat(sprintf("Correlation between daily model error and |wind+solar forecast error|: r = %.2f\n",
            cor(all_days$MAE, abs(all_days$ws_forecast_error_pct), use = "complete.obs")))
write_csv(worst, "results/06_worst_days.csv")

# Error and bias by day type (this is how the calendar inputs were found)
daytype <- fc |>
  filter(method %in% c("reg_arima", FINAL)) |>
  mutate(type = case_when(date %in% DE_HOLIDAYS ~ "public holiday",
                          wday(date, week_start = 1) == 6 ~ "Saturday",
                          wday(date, week_start = 1) == 7 ~ "Sunday",
                          wday(date, week_start = 1) == 1 ~ "Monday",
                          TRUE ~ "Tue-Fri")) |>
  group_by(type, method) |>
  summarise(days = n_distinct(date), MAE = round(mean(abs(forecast - actual)), 1),
            bias = round(mean(forecast - actual), 1), .groups = "drop") |>
  pivot_wider(names_from = method, values_from = c(MAE, bias))
cat("\nBy day type (bias > 0 = forecast too high):\n")
print(as.data.frame(daytype), row.names = FALSE)
write_csv(daytype, "results/06_by_day_type.csv")

# ---- 7. What it means for the app ---------------------------------------------------------------
saving <- s$daily |>
  filter(method %in% c(show, "baseline_mean28")) |>
  group_by(method) |>
  summarise(g_saved_per_kwh = mean(day_mean - got_mean),
            g_possible_per_kwh = mean(day_mean - best_mean), .groups = "drop") |>
  mutate(model = labels[method],
         kg_per_year_1_load_per_week = round(g_saved_per_kwh * KWH_PER_LOAD * 52 / 1000, 1),
         across(c(g_saved_per_kwh, g_possible_per_kwh), \(x) round(x))) |>
  arrange(-g_saved_per_kwh) |>
  select(model, g_saved_per_kwh, g_possible_per_kwh, kg_per_year_1_load_per_week)
cat("\n=== 7. CO2 saved by running a 3-hour appliance in the forecast window instead of a random time ===\n")
print(as.data.frame(saving), row.names = FALSE)
cat(sprintf("(kg per year assumes %.1f kWh per load, one load per week)\n", KWH_PER_LOAD))
write_csv(saving, "results/06_app_saving.csv")

# ---- Overview figure ------------------------------------------------------------------------
p1 <- final_table |>
  mutate(model = reorder(model, -MAE)) |>
  ggplot(aes(MAE, model, fill = step)) +
  geom_col() + geom_text(aes(label = MAE), hjust = -0.15, size = 3.4) +
  scale_fill_manual(values = c("Step 3: baseline" = "#C9D6CF", "Step 4: own history" = "#1B4332",
                               "Step 5: + day-ahead inputs" = "#40916C")) +
  scale_x_continuous(expand = expansion(mult = c(0, 0.1))) +
  labs(title = "All models: next-day forecast error over 365 test days",
       subtitle = "Forecast made at 18:00 the day before, same days and data for every model",
       x = "MAE (g CO2 / kWh)", y = NULL, fill = NULL) +
  theme(legend.position = "bottom")
ggsave("figures/06_1_all_models.png", p1, width = 9, height = 4.8, dpi = 150, bg = "white")
