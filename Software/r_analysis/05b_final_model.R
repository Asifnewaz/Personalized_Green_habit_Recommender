# =============================================================================
# Step 5b – Fit, save and use the FINAL model (regression with ARIMA errors)
# The backtest in 05_regression.R fits the model 365 times to measure accuracy.
# This script fits it ONCE on the newest 8 weeks, the way the nightly job will:
#   1. fit CO2 ~ ws_share + ws_share² + load + day type, with ARIMA errors -> show what it learned
#   2. save it                                                 -> models/reg_arima_model.rds
#   3. load it again and forecast tomorrow's 24 hours with 80% / 95% intervals,
#      using SMARD's day-ahead forecasts for tomorrow as inputs
#   4. find tomorrow's greenest 3-hour window
#
# ws_share = forecast (wind + solar) / forecast load, from SMARD's day-ahead data.
#
# Needs: data/processed/smard_hourly.csv (with tomorrow's day-ahead forecasts), 00_helpers.R
# Output: models/reg_arima_model.rds, results/05b_tomorrow_forecast.csv,
#         figures/05b_tomorrow_forecast.png
# =============================================================================

pkgs <- c("readr", "dplyr", "lubridate", "ggplot2", "forecast")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, \(p) suppressPackageStartupMessages(library(p, character.only = TRUE))))
source("00_helpers.R")
for (dir in c("models", "results", "figures")) dir.create(dir, showWarnings = FALSE)

TRAIN_HOURS <- 24 * 7 * 8

# ---- 1. Training data: the newest 8 weeks -------------------------------------------
d <- read_csv("data/processed/smard_hourly.csv", show_col_types = FALSE)
g <- build_grid(d)
y <- flat_series(g$Y)                         # hourly, local days, 24 values per day
n <- length(y)
# Grid position -> local clock time (counted in days + hour, so clock changes don't shift it)
grid_time <- function(k) {
  day <- g$dates[1] + (k - 1) %/% 24
  make_datetime(year(day), month(day), mday(day), (k - 1) %% 24, tz = "Europe/Berlin")
}
last_t      <- grid_time(n)                   # last published hour
last_hour   <- (n - 1) %% 24
target_date <- as.Date(last_t, tz = "Europe/Berlin") + 1
h <- (23 - last_hour) + 24                    # rest of today + all of tomorrow

X_all <- day_ahead_inputs(d, calendar = TRUE)   # see 00_helpers.R
if (nrow(X_all) < n + h) stop("SMARD day-ahead forecasts for tomorrow are not in the data yet. ",
                             "Download the 'Prognostizierte' files again after 18:00.")
tr  <- (n - TRAIN_HOURS + 1):n
fu  <- (n + 1):(n + h)
x   <- tail(y, TRAIN_HOURS)
train_from <- grid_time(n - TRAIN_HOURS + 1)

# ---- 2. Fit ------------------------------------------------------------------------------
model <- auto.arima(x, xreg = X_all[tr, ], seasonal = FALSE)

cat("=====================================================================\n")
cat(" Final model: regression on SMARD day-ahead forecasts, with ARIMA errors\n")
cat("=====================================================================\n")
cat("Trained on :", format(train_from, "%d %b %Y %H:%M"), "to",
    format(last_t, "%d %b %Y %H:%M"), "(", TRAIN_HOURS, "hours = 8 weeks )\n")
cat("Inputs: ws_share = forecast (wind + solar) / forecast load, its square, forecast load (GW),\n        and day type (saturday, sunday_holiday, monday; 0/1)\n\n")
print(model)
b <- coef(model)
cat(sprintf("\nReading the coefficients: going from 20%% to 60%% wind + solar share changes CO2 by about %+d g/kWh (at the same load).\n",
            round(b[["ws_share"]] * 0.4 + b[["ws_share2"]] * (0.6^2 - 0.2^2))))

# ---- 3. Save, load, forecast ------------------------------------------------------------
bundle <- list(
  model        = model,
  description  = "CO2 intensity (g/kWh) ~ ws_share + ws_share^2 + load_gw + day type, ARIMA errors; SMARD data",
  inputs       = colnames(X_all),
  trained_from = train_from,
  trained_to   = last_t,
  train_hours  = TRAIN_HOURS,
  backtest     = "MAE 28.8 g/kWh over 365 days (best baseline 86.5, MSTL + ARIMA 78.1), see results/06_final_metrics.csv",
  created      = Sys.time()
)
saveRDS(bundle, "models/reg_arima_model.rds")
cat("\nSaved: models/reg_arima_model.rds (",
    round(file.size("models/reg_arima_model.rds") / 1024), "KB )\n")

loaded <- readRDS("models/reg_arima_model.rds")          # what the API / nightly job would do
fc <- forecast(loaded$model, xreg = X_all[fu, ], level = c(80, 95))

tomorrow <- tibble(
  date       = target_date,
  hour       = 0:23,
  g_per_kwh  = round(pmax(tail(as.numeric(fc$mean), 24), 0)),
  lo80 = round(pmax(tail(fc$lower[, 1], 24), 0)), hi80 = round(tail(fc$upper[, 1], 24)),
  lo95 = round(pmax(tail(fc$lower[, 2], 24), 0)), hi95 = round(tail(fc$upper[, 2], 24))
)
write_csv(tomorrow, "results/05b_tomorrow_forecast.csv")

# ---- 4. Green window ---------------------------------------------------------------------
ws    <- best_start(tomorrow$g_per_kwh)
w_avg <- round(mean(tomorrow$g_per_kwh[(ws + 1):(ws + 3)]))
day_avg <- round(mean(tomorrow$g_per_kwh))
cat("\nForecast for", format(target_date, "%A %d %B %Y"), "(g CO2/kWh):\n")
print(as.data.frame(tomorrow[, c("hour", "g_per_kwh", "lo80", "hi80")]), row.names = FALSE)
cat(sprintf("\nGreenest 3-hour window: %02d:00-%02d:00, %d g/kWh on average (day average %d, %d%% cleaner)\n",
            ws, ws + 3, w_avg, day_avg, round(100 * (day_avg - w_avg) / day_avg)))

# API-style output, as in backend/API_REQUIREMENTS.md section 5.6
cat("\nAs the app will receive it (GET /grid/intensity):\n")
cat(sprintf('{ "date": "%s", "kind": "forecast", "source": "SMARD", "grams_per_kwh": [%s] }\n',
            target_date, paste(tomorrow$g_per_kwh, collapse = ",")))

# ---- Plot ----------------------------------------------------------------------------------
hist_df <- tibble(t = grid_time((n - 71):n), y = tail(y, 72))
fc_df   <- tomorrow |> mutate(t = make_datetime(year(date), month(date), mday(date), hour, tz = "Europe/Berlin"))
gap_df  <- tibble(t = last_t + hours(0:(h - 23)),                 # rest of today, joins the lines
                  y = c(tail(y, 1), head(as.numeric(fc$mean), h - 23)))
w_from  <- make_datetime(year(target_date), month(target_date), mday(target_date), ws, tz = "Europe/Berlin")

p <- ggplot() +
  annotate("rect", xmin = w_from, xmax = w_from + hours(3), ymin = -Inf, ymax = Inf,
           fill = "#95D5B2", alpha = 0.45) +
  annotate("text", x = w_from + minutes(90), y = max(fc_df$hi95, hist_df$y) * 1.02,
           label = sprintf("Green window\n%02d-%02d h", ws, ws + 3),
           size = 3.3, colour = "#1B4332", vjust = 0) +
  geom_ribbon(data = fc_df, aes(t, ymin = lo95, ymax = hi95), fill = "#40916C", alpha = 0.12) +
  geom_ribbon(data = fc_df, aes(t, ymin = lo80, ymax = hi80), fill = "#40916C", alpha = 0.22) +
  geom_line(data = hist_df, aes(t, y), colour = "grey25", linewidth = 0.7) +
  geom_line(data = gap_df, aes(t, y), colour = "#40916C", linewidth = 0.7, linetype = "dashed") +
  geom_line(data = fc_df, aes(t, g_per_kwh), colour = "#40916C", linewidth = 1) +
  scale_y_continuous(expand = expansion(mult = c(0.02, 0.15))) +
  labs(title = paste("Tomorrow's CO2 forecast:", format(target_date, "%A %d %B %Y")),
       subtitle = "Grey: last 3 days (actual). Green: final model (SMARD day-ahead inputs + ARIMA errors), 80% and 95% intervals.",
       x = NULL, y = "g CO2 / kWh") +
  theme_minimal(base_size = 11)
ggsave("figures/05b_tomorrow_forecast.png", p, width = 9, height = 4.5, dpi = 150, bg = "white")
print(p)
