# =============================================================================
# Shared helpers for the time-series steps 3–6
# One place for the forecast setting and the scoring, so every model is
# evaluated exactly the same way. Use with: source("00_helpers.R")
# =============================================================================

KNOWN_UNTIL <- 16     # at 18:00, SMARD actuals are published up to about 16:00-17:00
TEST_DAYS   <- 365    # test period: the last 365 complete days

# ---- Day x hour grid ------------------------------------------------------------
# Rows = local dates, columns = hours 0-23. The doubled autumn hour is averaged,
# the missing spring hour is interpolated, so every day has exactly 24 values
# (needed for seasonal periods of exactly 24 and 168).
# col: which column to put in the grid (default the CO2 intensity; step 5 also
# builds grids for SMARD's day-ahead forecasts, which reach one day further).
build_grid <- function(d, col = "g_per_kwh") {
  g <- d |>
    dplyr::filter(!is.na(.data[[col]])) |>
    dplyr::group_by(date_local, hour_local) |>
    dplyr::summarise(y = mean(.data[[col]]), .groups = "drop") |>
    tidyr::complete(date_local = seq(min(date_local), max(date_local), by = "day"),
                    hour_local = 0:23) |>
    dplyr::arrange(date_local, hour_local)
  dates <- unique(g$date_local)
  Y <- matrix(g$y, ncol = 24, byrow = TRUE, dimnames = list(as.character(dates), 0:23))
  # Yi = same grid with short gaps (the missing spring DST hour) interpolated.
  # Use Yi for model INPUTS, Y (real values only) for SCORING.
  v  <- as.vector(t(Y)); ok <- which(!is.na(v)); last <- max(ok)
  v[1:last] <- stats::approx(ok, v[ok], xout = 1:last)$y
  Yi <- matrix(v, ncol = 24, byrow = TRUE, dimnames = dimnames(Y))
  list(Y = Y, Yi = Yi, dates = dates)
}

# Flat hourly series with short gaps (DST spring hour) filled by linear interpolation
flat_series <- function(Y) {
  v <- as.vector(t(Y))
  last_ok <- max(which(!is.na(v)))
  v <- v[1:last_ok]
  idx <- which(!is.na(v))
  stats::approx(idx, v[idx], xout = seq_along(v))$y
}

# Position in the flat series of "day i-1, 16:00" = the last value known at 18:00
# when forecasting day i
cutoff_index <- function(i) (i - 2) * 24 + KNOWN_UNTIL + 1

# Steps from the cutoff to the end of the target day: 17:00-23:00 today + 24 hours
H_AHEAD <- (23 - KNOWN_UNTIL) + 24

# Test days: complete days, last TEST_DAYS of them, with enough history
test_targets <- function(Y, min_history_days = 60) {
  ok <- rowSums(is.na(Y)) == 0
  tail(which(ok & seq_len(nrow(Y)) > min_history_days), TEST_DAYS)
}

# ---- Day-ahead inputs (steps 5-7) ---------------------------------------------------
# SMARD's day-ahead forecasts as model inputs, on the same flat hourly index as
# flat_series() (same start date, 24 values per day). They reach one day further
# than the actual data, which is what lets us forecast tomorrow.
#   ws_share  = forecast (wind + solar) / forecast load
#   ws_share2 = ws_share squared (the effect flattens at high shares)
#   load_gw   = forecast load in GW
#   calendar = TRUE adds day-type dummies (known in advance):
#   saturday, sunday_holiday (Sunday or nationwide public holiday), monday
day_ahead_inputs <- function(d, calendar = FALSE) {
  fc_grid <- function(col) build_grid(d, col)
  gl <- fc_grid("fc_load"); gws <- fc_grid("fc_wind_solar")
  ws <- as.vector(t(gws$Yi)) / as.vector(t(gl$Yi))
  X  <- cbind(ws_share = ws, ws_share2 = ws^2, load_gw = as.vector(t(gl$Yi)) / 1000)
  if (calendar) {
    day <- rep(gl$dates, each = 24)
    wd  <- lubridate::wday(day, week_start = 1)
    hol <- day %in% DE_HOLIDAYS
    X <- cbind(X, saturday       = as.numeric(wd == 6 & !hol),
                  sunday_holiday = as.numeric(wd == 7 | hol),
                  monday         = as.numeric(wd == 1 & !hol))
  }
  X
}

# Nationwide German public holidays 2023-2027 (Neujahr, Karfreitag, Ostermontag,
# 1. Mai, Christi Himmelfahrt, Pfingstmontag, 3. Oktober, 25./26. Dezember).
# Extend this list for later years.
DE_HOLIDAYS <- as.Date(c(
  paste0(2023:2027, "-01-01"), paste0(2023:2027, "-05-01"), paste0(2023:2027, "-10-03"),
  paste0(2023:2027, "-12-25"), paste0(2023:2027, "-12-26"),
  "2023-04-07", "2023-04-10", "2023-05-18", "2023-05-29",
  "2024-03-29", "2024-04-01", "2024-05-09", "2024-05-20",
  "2025-04-18", "2025-04-21", "2025-05-29", "2025-06-09",
  "2026-04-03", "2026-04-06", "2026-05-14", "2026-05-25",
  "2027-03-26", "2027-03-29", "2027-05-06", "2027-05-17"))

# ---- Scoring ----------------------------------------------------------------------
window_means <- function(v) (v[1:22] + v[2:23] + v[3:24]) / 3   # 3-hour windows starting 00..21
best_start   <- function(v) which.min(window_means(v)) - 1

season_of <- function(date) {
  m <- lubridate::month(date)
  factor(dplyr::case_when(m %in% c(12, 1, 2) ~ "Winter", m %in% 3:5 ~ "Spring",
                          m %in% 6:8 ~ "Summer", TRUE ~ "Autumn"),
         levels = c("Winter", "Spring", "Summer", "Autumn"))
}

# fc: tibble with method, date, hour, actual, forecast (24 rows per method and day)
score <- function(fc) {
  daily <- fc |>
    dplyr::group_by(method, date) |>
    dplyr::summarise(
      pred_start = best_start(forecast[order(hour)]),
      true_start = best_start(actual[order(hour)]),
      day_mean   = mean(actual),
      best_mean  = min(window_means(actual[order(hour)])),
      got_mean   = window_means(actual[order(hour)])[pred_start + 1],
      .groups = "drop") |>
    dplyr::mutate(saving_captured = 100 * (day_mean - got_mean) / (day_mean - best_mean),
                  season = season_of(date))

  metrics <- fc |>
    dplyr::mutate(err = forecast - actual) |>
    dplyr::group_by(method) |>
    dplyr::summarise(MAE  = mean(abs(err)), RMSE = sqrt(mean(err^2)),
                     MAPE = 100 * mean(abs(err) / actual), .groups = "drop") |>
    dplyr::left_join(daily |>
                       dplyr::group_by(method) |>
                       dplyr::summarise(window_exact    = 100 * mean(pred_start == true_start),
                                        window_pm1      = 100 * mean(abs(pred_start - true_start) <= 1),
                                        # winter first: the next line overwrites saving_captured
                                        winter_saving   = mean(saving_captured[season == "Winter"]),
                                        saving_captured = mean(saving_captured),
                                        .groups = "drop"),
                     by = "method") |>
    dplyr::arrange(MAE) |>
    dplyr::mutate(dplyr::across(where(is.numeric), \(x) round(x, 1)))

  by_season <- fc |>
    dplyr::mutate(season = season_of(date)) |>
    dplyr::group_by(method, season) |>
    dplyr::summarise(MAE = round(mean(abs(forecast - actual))), .groups = "drop") |>
    tidyr::pivot_wider(names_from = season, values_from = MAE)

  list(metrics = metrics, daily = daily, by_season = by_season)
}
