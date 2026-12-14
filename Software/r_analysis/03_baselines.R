# =============================================================================
# Step 3 – Time series: baselines
# How good are simple rules at predicting TOMORROW's 24 hourly CO2 values?
# Every real model (steps 4–5) must beat the best of these.
#
# Forecast setting (same as the app): every day at 18:00 we forecast the next day,
# 00:00–23:00. At 18:00, SMARD actuals are published up to about 16:00–17:00,
# so we only let the rules use today's hours 00–16.
#
# Baselines
#   latest  – same hour on the most recent day we have (today for 00–16, yesterday for 17–23)
#   week    – same hour 7 days earlier (weekday effect included)
#   mean7   – average of the same hour over the last 7 available days
#   mean28  – average of the same hour over the last 28 available days
#
# Test period: the last 365 days (all seasons). Days with a daylight-saving
# change (23 hours) are left out.
#
# Metrics
#   MAE, RMSE (g/kWh), MAPE (%)       – how close the 24 values are
#   window_exact / window_pm1          – does it pick the right greenest 3-hour window (exact / ±1 h)?
#   saving_captured                    – % of the possible CO2 saving the user gets by
#                                        following the forecast window (100% = perfect)
#
# Needs: data/processed/smard_hourly.csv (01_prepare_data.R)
# Output: results/03_baseline_metrics.csv, results/03_daily_scores.csv, figures/03_*.png
# =============================================================================

pkgs <- c("readr", "dplyr", "tidyr", "lubridate", "ggplot2", "patchwork")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, library, character.only = TRUE))

dir.create("figures", showWarnings = FALSE)
dir.create("results", showWarnings = FALSE)
theme_set(theme_minimal(base_size = 11))
GREEN <- "#40916C"; ORANGE <- "#E76F51"; INK <- "#1B4332"

TEST_DAYS   <- 365
KNOWN_UNTIL <- 16          # last hour of "today" that is published by 18:00

# ---- Day x hour matrix (rows = local dates, columns = hours 0–23) ------------------
d <- read_csv("data/processed/smard_hourly.csv", show_col_types = FALSE) |>
  filter(!is.na(g_per_kwh))

grid <- d |>
  group_by(date_local, hour_local) |>               # autumn DST: the doubled 02:00 is averaged
  summarise(y = mean(g_per_kwh), .groups = "drop") |>
  complete(date_local = seq(min(date_local), max(date_local), by = "day"),
           hour_local = 0:23) |>
  arrange(date_local, hour_local)

dates <- unique(grid$date_local)
Y <- matrix(grid$y, ncol = 24, byrow = TRUE, dimnames = list(as.character(dates), 0:23))

# Inputs use Yi: the same grid with the missing spring daylight-saving hour interpolated
# (otherwise every 28-day average that touches that day would be missing).
# Scoring uses Y: real values only.
v  <- as.vector(t(Y)); ok <- which(!is.na(v)); last_ok <- max(ok)
v[1:last_ok] <- approx(ok, v[ok], xout = 1:last_ok)$y
Yi <- matrix(v, ncol = 24, byrow = TRUE, dimnames = dimnames(Y))

# ---- Baseline rules (i = row of the target day; i-1 = "today" when forecasting) --------
today_h <- 1:(KNOWN_UNTIL + 1)        # matrix columns for hours 00–16
late_h  <- (KNOWN_UNTIL + 2):24       # hours 17–23, not yet published today

latest <- function(i) c(Yi[i - 1, today_h], Yi[i - 2, late_h])
week   <- function(i) Yi[i - 7, ]
mean_k <- function(k) function(i) c(colMeans(Yi[(i - k):(i - 1), today_h, drop = FALSE]),
                                    colMeans(Yi[(i - k - 1):(i - 2), late_h, drop = FALSE]))
methods <- list(latest = latest, week = week, mean7 = mean_k(7), mean28 = mean_k(28))

# ---- Green-window helpers -------------------------------------------------------------
window_means <- function(v) (v[1:22] + v[2:23] + v[3:24]) / 3     # windows starting 00..21
best_start   <- function(v) which.min(window_means(v)) - 1

# ---- Backtest -------------------------------------------------------------------------
complete_day <- rowSums(is.na(Y)) == 0
targets <- tail(which(complete_day & seq_along(dates) > 30), TEST_DAYS)
cat("Test period:", format(dates[min(targets)]), "to", format(dates[max(targets)]),
    "|", length(targets), "days\n\n")

hourly <- list(); daily <- list()
for (m in names(methods)) {
  for (i in targets) {
    f <- methods[[m]](i); a <- Y[i, ]
    if (anyNA(f)) next
    hourly[[length(hourly) + 1]] <- tibble(method = m, date = dates[i], hour = 0:23,
                                           actual = a, forecast = f)
    wa <- window_means(a)
    ps <- best_start(f); as <- best_start(a)
    daily[[length(daily) + 1]] <- tibble(
      method = m, date = dates[i],
      pred_start = ps, true_start = as,
      day_mean   = mean(a),
      best_mean  = min(wa),
      got_mean   = wa[ps + 1]                       # what the user really gets in the predicted window
    )
  }
}
hourly <- bind_rows(hourly) |> mutate(err = forecast - actual)
daily  <- bind_rows(daily) |>
  mutate(saving_captured = 100 * (day_mean - got_mean) / (day_mean - best_mean),
         season = case_when(month(date) %in% c(12, 1, 2) ~ "Winter",
                            month(date) %in% 3:5         ~ "Spring",
                            month(date) %in% 6:8         ~ "Summer",
                            TRUE                         ~ "Autumn"),
         season = factor(season, levels = c("Winter", "Spring", "Summer", "Autumn")))

metrics <- hourly |>
  group_by(method) |>
  summarise(MAE  = mean(abs(err)), RMSE = sqrt(mean(err^2)),
            MAPE = 100 * mean(abs(err) / actual), .groups = "drop") |>
  left_join(daily |>
              group_by(method) |>
              summarise(window_exact    = 100 * mean(pred_start == true_start),
                        window_pm1      = 100 * mean(abs(pred_start - true_start) <= 1),
                        saving_captured = mean(saving_captured), .groups = "drop"),
            by = "method") |>
  arrange(MAE) |>
  mutate(across(where(is.numeric), \(x) round(x, 1)))

cat("Baseline results (lower MAE/RMSE/MAPE = better, higher window/saving = better):\n")
print(as.data.frame(metrics), row.names = FALSE)
write_csv(metrics, "results/03_baseline_metrics.csv")
write_csv(daily,   "results/03_daily_scores.csv")

by_season <- hourly |>
  left_join(distinct(daily, date, season), by = "date") |>
  group_by(method, season) |>
  summarise(MAE = round(mean(abs(err))), .groups = "drop") |>
  pivot_wider(names_from = season, values_from = MAE)
cat("\nMAE by season (g/kWh):\n"); print(as.data.frame(by_season), row.names = FALSE)

best <- metrics$method[1]
cat("\nBest baseline:", best, "-> MAE", metrics$MAE[1], "g/kWh,",
    metrics$saving_captured[1], "% of the possible saving captured.\n",
    "This is the bar for steps 4 and 5.\n")

# ---- Figures ------------------------------------------------------------------------------
p1 <- hourly |>
  group_by(method, hour) |>
  summarise(MAE = mean(abs(err)), .groups = "drop") |>
  ggplot(aes(hour, MAE, colour = method)) +
  geom_line(linewidth = 0.9) +
  geom_vline(xintercept = KNOWN_UNTIL + 0.5, linetype = "dashed", colour = "grey50") +
  scale_x_continuous(breaks = seq(0, 23, 3)) +
  scale_colour_manual(values = c(latest = GREEN, week = ORANGE, mean7 = INK, mean28 = "#93A89D")) +
  labs(title = "Baseline error by hour of the forecast day",
       subtitle = paste0("Mean absolute error over the last ", length(targets),
                         " days. Forecast made at 18:00 the day before."),
       x = "Hour of the forecast day (local time)", y = "MAE (g CO2 / kWh)", colour = NULL)
ggsave("figures/03_1_mae_by_hour.png", p1, width = 9, height = 4, dpi = 150, bg = "white")

ex_from <- max(hourly$date) - 13
p2 <- hourly |>
  filter(date >= ex_from, method %in% c("latest", "mean7")) |>
  mutate(t = as.POSIXct(date) + hours(hour)) |>
  ggplot(aes(t)) +
  geom_line(aes(y = actual), colour = "grey30", linewidth = 0.6) +
  geom_line(aes(y = forecast, colour = method), linewidth = 0.6, alpha = 0.9) +
  scale_colour_manual(values = c(latest = GREEN, mean7 = ORANGE)) +
  labs(title = "Last 14 test days: actual (grey) vs two baselines",
       subtitle = "Simple rules miss every change in the weather: they repeat the past",
       x = NULL, y = "g CO2 / kWh", colour = NULL)
ggsave("figures/03_2_example_forecasts.png", p2, width = 9, height = 4, dpi = 150, bg = "white")

p3 <- daily |>
  filter(method == best) |>
  ggplot(aes(season, saving_captured)) +
  geom_boxplot(fill = GREEN, alpha = 0.35, outlier.size = 0.4) +
  coord_cartesian(ylim = c(-100, 100)) +
  labs(title = paste0("Share of the possible CO2 saving captured (baseline: ", best, ")"),
       subtitle = "100% = picked the true greenest window | below 0% = worse than a random time",
       x = NULL, y = "% of possible saving")
ggsave("figures/03_3_saving_captured.png", p3, width = 9, height = 4, dpi = 150, bg = "white")
