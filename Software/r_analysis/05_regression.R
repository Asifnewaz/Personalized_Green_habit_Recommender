# =============================================================================
# Step 5 – Time series: dynamic regression with SMARD's day-ahead forecasts
# Steps 3–4 only used the CO2 series' own past, so they cannot see a change in the
# weather coming. Here the model also gets SMARD's DAY-AHEAD forecasts for
# tomorrow: wind, solar and load. These are published before 18:00 the day before
# (EU Regulation 543/2013: load forecast by ~10:00, wind and solar by 18:00),
# so they are really available when the app's forecast is made.
#
# Main input:  ws_share = forecast (wind + solar) / forecast load
#   It explains 85% of the variation in CO2 intensity over 2023–2026, and 94%
#   over the last 8 weeks (step 2 found 78% for wind + solar alone).
#
# Models (trained on the last 8 weeks before each forecast, like step 4)
#   reg_lm            linear regression: y ~ ws_share + ws_share² + load. No time dynamics.
#   reg_arima         same regression, with ARIMA errors (dynamic regression):
#                     the errors carry information over time, e.g. if today the grid was
#                     dirtier than the inputs suggest (imports, coal vs gas), that is
#                     partly carried into tomorrow
#   reg_arima_fourier reg_arima + Fourier terms for a daily pattern the inputs don't explain
#   reg_arima_cal     reg_arima + calendar inputs: Saturday, Sunday/holiday, Monday.  FINAL MODEL
#                     Added after step 6 found that the ARIMA errors carry Friday's state into
#                     Saturday (+26 g/kWh bias) and Sunday's into Monday (-39 g/kWh).
# For comparison: mstl_arima (best of step 4) and the two best baselines,
# read from results/04_forecasts.csv, so all models share the same test days.
#
# No look-ahead: training uses the day-ahead FORECAST values (as published) for the
# past too, never the actual wind and solar.
#
# Runtime: about 4 minutes.
# Needs: data/processed/smard_hourly.csv, 00_helpers.R, results/04_forecasts.csv
# Output: results/05_metrics.csv, results/05_forecasts.csv, figures/05_*.png
# =============================================================================

pkgs <- c("readr", "dplyr", "tidyr", "lubridate", "ggplot2", "forecast")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, \(p) suppressPackageStartupMessages(library(p, character.only = TRUE))))
source("00_helpers.R")
dir.create("figures", showWarnings = FALSE); dir.create("results", showWarnings = FALSE)
theme_set(theme_minimal(base_size = 11))

TRAIN_HOURS <- 24 * 7 * 8
ARIMA_REFIT <- 7
K_DAILY     <- 4

# ---- Data: CO2 grid + grids of the day-ahead forecasts (one day longer) ------------------
d <- read_csv("data/processed/smard_hourly.csv", show_col_types = FALSE)
g <- build_grid(d); Y <- g$Y; dates <- g$dates
y_all <- flat_series(Y)

X_all <- day_ahead_inputs(d)                    # see 00_helpers.R
X_cal <- day_ahead_inputs(d, calendar = TRUE)   # + Saturday, Sunday/holiday, Monday

targets <- test_targets(Y)
cat("Test period:", format(dates[min(targets)]), "to", format(dates[max(targets)]),
    "|", length(targets), "days\n")

tomorrow <- function(v) pmax(tail(as.numeric(v), 24), 0)

# ---- Backtest --------------------------------------------------------------------------
rows <- list()
add <- function(method, i, f) {
  rows[[length(rows) + 1]] <<- tibble(method = method, date = dates[i], hour = 0:23,
                                      actual = Y[i, ], forecast = f)
}
fit_ra <- NULL; fit_raf <- NULL; fit_rac <- NULL
t0 <- Sys.time()

for (n in seq_along(targets)) {
  i   <- targets[n]
  end <- cutoff_index(i)
  tr  <- (end - TRAIN_HOURS + 1):end            # training hours
  fu  <- (end + 1):(end + H_AHEAD)              # rest of today + tomorrow
  y   <- y_all[tr]
  Xtr <- X_all[tr, ]; Xfu <- X_all[fu, ]

  # 1. Plain regression
  lm_fit <- lm(y ~ ., data = data.frame(y = y, Xtr))
  add("reg_lm", i, tomorrow(predict(lm_fit, newdata = data.frame(Xfu))))

  # 2. Regression with ARIMA errors
  if (is.null(fit_ra) || (n - 1) %% ARIMA_REFIT == 0) {
    fit_ra <- auto.arima(y, xreg = Xtr, seasonal = FALSE)
  }
  upd <- Arima(y, model = fit_ra, xreg = Xtr)
  add("reg_arima", i, tomorrow(forecast(upd, xreg = Xfu)$mean))

  # 3. + daily Fourier terms
  x  <- msts(y, seasonal.periods = 24)
  Ftr <- cbind(Xtr, fourier(x, K = K_DAILY))
  Ffu <- cbind(Xfu, fourier(x, K = K_DAILY, h = H_AHEAD))
  if (is.null(fit_raf) || (n - 1) %% ARIMA_REFIT == 0) {
    fit_raf <- auto.arima(y, xreg = Ftr, seasonal = FALSE)
  }
  updf <- Arima(y, model = fit_raf, xreg = Ftr)
  add("reg_arima_fourier", i, tomorrow(forecast(updf, xreg = Ffu)$mean))

  # 4. + calendar inputs (final model)
  if (is.null(fit_rac) || (n - 1) %% ARIMA_REFIT == 0) {
    fit_rac <- auto.arima(y, xreg = X_cal[tr, ], seasonal = FALSE)
  }
  updc <- Arima(y, model = fit_rac, xreg = X_cal[tr, ])
  add("reg_arima_cal", i, tomorrow(forecast(updc, xreg = X_cal[fu, ])$mean))

  if (n %% 60 == 0) cat(sprintf("  %3d / %d days  (%.1f min)\n", n, length(targets),
                                as.numeric(difftime(Sys.time(), t0, units = "mins"))))
}

prev <- read_csv("results/04_forecasts.csv", show_col_types = FALSE) |>
  filter(method %in% c("mstl_arima", "baseline_latest", "baseline_mean28"))
fc <- bind_rows(bind_rows(rows), prev)

# ---- Results ------------------------------------------------------------------------------
s <- score(fc)
options(width = 150)
cat("\nResults over", length(targets), "test days (MAE/RMSE in g/kWh; window and saving in %):\n")
print(as.data.frame(s$metrics), row.names = FALSE)
cat("\nMAE by season (g/kWh):\n"); print(as.data.frame(s$by_season), row.names = FALSE)

m  <- s$metrics
b  <- m$MAE[m$method == "baseline_latest"]; s4 <- m$MAE[m$method == "mstl_arima"]
# Final choice: reg_arima_cal. Without calendar inputs, reg_arima and reg_arima_fourier
# tie (29.7); Fourier terms add nothing, calendar inputs do (significant, see step 6).
best <- m |> filter(method == "reg_arima_cal")
cat(sprintf("\nChosen step-5 model: %s, MAE %.1f  (%.0f%% better than the best baseline, %.0f%% better than step 4)\n",
            best$method, best$MAE, 100 * (b - best$MAE) / b, 100 * (s4 - best$MAE) / s4))
cat("Coefficients of the last reg_arima_cal fit:\n"); print(round(coef(fit_rac), 3))

write_csv(m,  "results/05_metrics.csv")
write_csv(bind_rows(rows), "results/05_forecasts.csv")

# ---- Figures ----------------------------------------------------------------------------------
cols <- c(baseline_latest = "#93A89D", baseline_mean28 = "#C9D6CF", mstl_arima = "#1B4332",
          reg_lm = "#FFCB42", reg_arima = "#95D5B2", reg_arima_fourier = "#E76F51",
          reg_arima_cal = "#40916C")

p1 <- m |>
  mutate(method = reorder(method, -MAE)) |>
  ggplot(aes(MAE, method, fill = method)) +
  geom_col(show.legend = FALSE) +
  geom_text(aes(label = MAE), hjust = -0.15, size = 3.5) +
  scale_fill_manual(values = cols) +
  scale_x_continuous(expand = expansion(mult = c(0, 0.12))) +
  labs(title = "Next-day forecast error: with SMARD day-ahead inputs (reg_*) vs without",
       subtitle = paste("Mean absolute error over", length(targets),
                        "test days, forecast made at 18:00 the day before"),
       x = "MAE (g CO2 / kWh)", y = NULL)
ggsave("figures/05_1_mae_comparison.png", p1, width = 9, height = 4, dpi = 150, bg = "white")

p2 <- s$daily |>
  filter(method %in% c("baseline_latest", "mstl_arima", best$method)) |>
  mutate(method = factor(method, levels = c("baseline_latest", "mstl_arima", best$method))) |>
  group_by(method, season) |>
  summarise(saving = mean(saving_captured), .groups = "drop") |>
  ggplot(aes(season, saving, fill = method)) +
  geom_col(position = position_dodge(width = 0.8), width = 0.75) +
  geom_text(aes(label = round(saving)), position = position_dodge(width = 0.8),
            vjust = -0.4, size = 3) +
  scale_fill_manual(values = cols) +
  scale_y_continuous(limits = c(0, 105)) +
  labs(title = "Share of the possible CO2 saving the user captures",
       subtitle = "100% = the forecast always finds the true greenest 3-hour window",
       x = NULL, y = "% of possible saving", fill = NULL)
ggsave("figures/05_2_saving_by_season.png", p2, width = 9, height = 4, dpi = 150, bg = "white")

ex_from <- max(fc$date) - 13
p3 <- fc |>
  filter(date >= ex_from, method %in% c("mstl_arima", best$method)) |>
  mutate(t = make_datetime(year(date), month(date), mday(date), hour, tz = "Europe/Berlin")) |>
  ggplot(aes(t)) +
  geom_line(aes(y = actual), colour = "grey30", linewidth = 0.6) +
  geom_line(aes(y = forecast, colour = method), linewidth = 0.6) +
  scale_colour_manual(values = cols) +
  labs(title = "Last 14 test days: actual (grey) vs step 4 and step 5 models",
       subtitle = "With the wind and solar forecast, the model sees weather changes coming",
       x = NULL, y = "g CO2 / kWh", colour = NULL)
ggsave("figures/05_3_example_forecasts.png", p3, width = 9, height = 4, dpi = 150, bg = "white")
