# ==============================================================================
# Module: r_service/R/forecast_co2.R
# Sprint: Sprint 4 (Home Energy Coach - R Analytics Engine)
# Description: Multi-seasonal STL decomposition (24h + 168h), a rolling-origin
#              back-test of STL+ETS, Harmonic ARIMA, Seasonal Naive, and
#              reg_arima_cal (day-ahead wind/solar/load + calendar regression
#              with ARIMA errors when fc_wind_solar & fc_load are available),
#              plus a 24-hour forecast of German grid CO2 intensity with up to
#              three non-overlapping 3-hour green windows.
# ==============================================================================

suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(lubridate)
  library(readr)
  library(forecast)
  library(here)
})

source(here::here("r_service", "R", "grid_status.R"), local = TRUE)

DAY_LABELS               <- c("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
GREEN_WINDOW_HOURS       <- 3
N_GREEN_WINDOWS          <- 3
BACKTEST_MIN_TRAIN_HOURS <- 336  # 2 weeks, needed for the 168h weekly season
BACKTEST_TARGET_DAYS     <- 28   # success criterion: at least four weeks
WINDOW_OVERLAP_TARGET    <- 0.70 # success criterion: overlap on >= 70% of days
REG_ARIMA_REFIT_EVERY    <- 7    # refit auto.arima order every 7 origins in back-test

# Nationwide German public holidays 2023-2027 (aligned with 00_helpers.R)
DE_HOLIDAYS <- as.Date(c(
  paste0(2023:2027, "-01-01"), paste0(2023:2027, "-05-01"), paste0(2023:2027, "-10-03"),
  paste0(2023:2027, "-12-25"), paste0(2023:2027, "-12-26"),
  "2023-04-07", "2023-04-10", "2023-05-18", "2023-05-29",
  "2024-03-29", "2024-04-01", "2024-05-09", "2024-05-20",
  "2025-04-18", "2025-04-21", "2025-05-29", "2025-06-09",
  "2026-04-03", "2026-04-06", "2026-05-14", "2026-05-25",
  "2027-03-26", "2027-03-29", "2027-05-06", "2027-05-17"
))

# ------------------------------------------------------------------------------
# 1. Load & Prepare Gap-Free Multi-Seasonal Time Series (msts: 24h & 168h)
# ------------------------------------------------------------------------------
prepare_grid_series <- function(input_path = here::here("r_service", "data", "smard_uba_hourly.csv")) {
  if (!file.exists(input_path)) {
    stop("SMARD UBA hourly CSV not found at: ", input_path, " - run smard_uba_ingest.R first.")
  }

  raw_df <- read_csv(input_path, show_col_types = FALSE) %>%
    mutate(datetime = with_tz(as_datetime(datetime), tzone = "Europe/Berlin")) %>%
    arrange(datetime) %>%
    distinct(datetime, .keep_all = TRUE)

  # Build complete hourly sequence and linearly interpolate any rare API gaps
  full_grid <- tibble(
    datetime = seq(min(raw_df$datetime), max(raw_df$datetime), by = "1 hour")
  ) %>%
    left_join(raw_df, by = "datetime") %>%
    mutate(
      co2_g_per_kwh = approx(
        x    = seq_along(co2_g_per_kwh),
        y    = co2_g_per_kwh,
        xout = seq_along(co2_g_per_kwh),
        rule = 2
      )$y
    )

  # Interpolate optional day-ahead forecast columns if present
  for (col in c("fc_wind_solar", "fc_load")) {
    if (col %in% names(full_grid) && any(!is.na(full_grid[[col]]))) {
      full_grid[[col]] <- approx(
        x    = seq_along(full_grid[[col]]),
        y    = full_grid[[col]],
        xout = seq_along(full_grid[[col]]),
        rule = 2
      )$y
    }
  }

  co2_msts <- msts(full_grid$co2_g_per_kwh, seasonal.periods = c(24, 168))

  return(list(df = full_grid, msts = co2_msts))
}

# ------------------------------------------------------------------------------
# 2. Day-Ahead Regressor Helpers (for reg_arima_cal)
# ------------------------------------------------------------------------------
build_calendar_xreg <- function(dates_vec) {
  wd  <- lubridate::wday(dates_vec, week_start = 1)
  hol <- dates_vec %in% DE_HOLIDAYS
  cbind(
    saturday       = as.numeric(wd == 6 & !hol),
    sunday_holiday = as.numeric(wd == 7 | hol),
    monday         = as.numeric(wd == 1 & !hol)
  )
}

has_valid_day_ahead_xreg <- function(df, required_rows) {
  needed_cols <- c("fc_wind_solar", "fc_load")
  if (is.null(df) || !all(needed_cols %in% names(df))) return(FALSE)
  if (nrow(df) < required_rows) return(FALSE)
  ws <- df$fc_wind_solar[seq_len(required_rows)]
  ld <- df$fc_load[seq_len(required_rows)]
  all(!is.na(ws)) && all(!is.na(ld)) && all(ld > 0)
}

build_reg_arima_cal_xreg <- function(df, start_idx, end_idx) {
  idx <- start_idx:end_idx
  ws  <- as.numeric(df$fc_wind_solar[idx]) / as.numeric(df$fc_load[idx])
  ld  <- as.numeric(df$fc_load[idx]) / 1000
  cal <- build_calendar_xreg(as.Date(df$datetime[idx], tz = "Europe/Berlin"))
  cbind(ws_share = ws, ws_share2 = ws^2, load_gw = ld, cal)
}

# ------------------------------------------------------------------------------
# 3. Fit & Forecast Candidate Models
#    (STL+ETS, Harmonic ARIMA, SNAIVE, and reg_arima_cal if day-ahead present)
# ------------------------------------------------------------------------------
generate_candidate_forecasts <- function(train_msts,
                                         h             = 24,
                                         grid_df       = NULL,
                                         train_end     = NULL,
                                         fut_times     = NULL,
                                         reg_arima_fit = NULL) {
  # Model 1: Multi-Seasonal STL Decomposition + ETS on seasonally adjusted series
  fc_stl_ets <- stlf(train_msts, method = "ets", h = h, level = 80, robust = TRUE)

  # Model 2: Dynamic Harmonic Regression (24h & 168h Fourier terms) + Auto-ARIMA
  xreg_train <- fourier(train_msts, K = c(4, 3))
  xreg_fut   <- fourier(train_msts, K = c(4, 3), h = h)
  fit_arima  <- auto.arima(train_msts, xreg = xreg_train, seasonal = FALSE,
                           stepwise = TRUE, approximation = TRUE)
  fc_arima   <- forecast(fit_arima, xreg = xreg_fut, h = h, level = 80)

  # Model 3: 24-Hour Seasonal Naive Baseline
  ts_24h    <- ts(as.numeric(train_msts), frequency = 24)
  fc_snaive <- snaive(ts_24h, h = h, level = 80)

  out <- list(
    stl_ets        = fc_stl_ets,
    harmonic_arima = fc_arima,
    snaive_24h     = fc_snaive
  )

  # Model 4 (Optional): reg_arima_cal (SMARD day-ahead wind/solar/load + calendar + ARIMA errors)
  if (!is.null(grid_df) && !is.null(train_end)) {
    fut_end <- train_end + h
    if (has_valid_day_ahead_xreg(grid_df, fut_end)) {
      X_tr <- build_reg_arima_cal_xreg(grid_df, 1, train_end)
      X_fu <- build_reg_arima_cal_xreg(grid_df, train_end + 1, fut_end)
      y_tr <- as.numeric(train_msts)

      if (is.null(reg_arima_fit)) {
        reg_arima_fit <- auto.arima(y_tr, xreg = X_tr, seasonal = FALSE,
                                    stepwise = TRUE, approximation = TRUE)
      }
      upd_rac           <- Arima(y_tr, model = reg_arima_fit, xreg = X_tr)
      out$reg_arima_cal <- forecast(upd_rac, xreg = X_fu, h = h, level = 80)
      attr(out, "reg_arima_fit") <- reg_arima_fit
    }
  }

  return(out)
}

# ------------------------------------------------------------------------------
# 4. Green-Window Helpers
# ------------------------------------------------------------------------------

#' Mean of each k-hour block starting at position i (NA where the block is incomplete)
rolling_window_mean <- function(x, k = GREEN_WINDOW_HOURS) {
  n   <- length(x)
  out <- rep(NA_real_, n)
  if (n >= k) {
    for (i in seq_len(n - k + 1)) out[i] <- mean(x[i:(i + k - 1)])
  }
  out
}

#' Pick up to n_windows non-overlapping k-hour windows with the lowest mean intensity
#' @return Integer vector the length of co2: window id (1 = cleanest) or NA
select_green_windows <- function(co2, window_len = GREEN_WINDOW_HOURS, n_windows = N_GREEN_WINDOWS) {
  window_avg <- rolling_window_mean(co2, window_len)
  window_id  <- rep(NA_integer_, length(co2))
  picked     <- 0L

  for (start in order(window_avg, na.last = NA)) {
    hours <- start:(start + window_len - 1)
    if (any(!is.na(window_id[hours]))) next
    picked           <- picked + 1L
    window_id[hours] <- picked
    if (picked >= n_windows) break
  }
  window_id
}

#' Start index of the single cleanest k-hour window
best_window_start <- function(co2, window_len = GREEN_WINDOW_HOURS) {
  which.min(rolling_window_mean(co2, window_len))
}

# ------------------------------------------------------------------------------
# 5. Rolling-Origin Back-Test (one 24h block per origin)
# ------------------------------------------------------------------------------
#' Re-fits every candidate model at each origin and scores the next 24 hours.
#' Also checks whether the forecast's cleanest 3h window overlaps the actual one.
run_rolling_backtest <- function(co2_vec,
                                 grid_df       = NULL,
                                 horizon_hours = 24,
                                 max_days      = BACKTEST_TARGET_DAYS,
                                 min_train     = BACKTEST_MIN_TRAIN_HOURS) {
  n_total   <- length(co2_vec)
  n_origins <- min(max_days, floor((n_total - min_train) / horizon_hours))
  if (n_origins < 1) {
    stop("Need at least ", min_train + horizon_hours, " hours for the back-test; found: ", n_total)
  }

  # Each origin is the last training hour; test blocks tile the most recent data
  origins <- n_total - horizon_hours * (n_origins:1)
  fit_rac <- NULL

  daily <- bind_rows(lapply(seq_along(origins), function(idx) {
    train_end    <- origins[idx]
    train_msts   <- msts(co2_vec[1:train_end], seasonal.periods = c(24, 168))
    actual       <- co2_vec[(train_end + 1):(train_end + horizon_hours)]
    actual_start <- best_window_start(actual)

    # Periodically re-select auto.arima order for reg_arima_cal to keep back-test fast
    if (!is.null(fit_rac) && (idx - 1) %% REG_ARIMA_REFIT_EVERY == 0) {
      fit_rac <- NULL
    }

    fcs <- generate_candidate_forecasts(
      train_msts    = train_msts,
      h             = horizon_hours,
      grid_df       = grid_df,
      train_end     = train_end,
      reg_arima_fit = fit_rac
    )
    if (!is.null(attr(fcs, "reg_arima_fit"))) {
      fit_rac <<- attr(fcs, "reg_arima_fit")
    }

    bind_rows(lapply(names(fcs), function(mname) {
      pred       <- as.numeric(fcs[[mname]]$mean)
      err        <- actual - pred
      pred_start <- best_window_start(pred)
      tibble(
        origin_index   = train_end,
        model          = mname,
        rmse           = sqrt(mean(err^2)),
        mae            = mean(abs(err)),
        mape           = mean(abs(err / actual)) * 100,
        window_overlap = abs(pred_start - actual_start) < GREEN_WINDOW_HOURS,
        window_exact   = pred_start == actual_start
      )
    }))
  }))

  summary <- daily %>%
    group_by(model) %>%
    summarise(
      n_days              = n(),
      RMSE                = round(mean(rmse), 2),
      MAE                 = round(mean(mae), 2),
      MAPE                = round(mean(mape), 2),
      window_overlap_rate = round(mean(window_overlap), 3),
      window_exact_rate   = round(mean(window_exact), 3),
      .groups             = "drop"
    ) %>%
    mutate(
      meets_overlap_target = n_days >= BACKTEST_TARGET_DAYS & window_overlap_rate >= WINDOW_OVERLAP_TARGET
    ) %>%
    arrange(RMSE)

  list(daily = daily, summary = summary)
}

# ------------------------------------------------------------------------------
# 6. Forecast Snapshot Reader (staleness is decided at read time)
# ------------------------------------------------------------------------------
read_forecast_snapshot <- function(path = here::here("r_service", "outputs", "co2_forecast_24h.csv"),
                                   now  = Sys.time()) {
  if (!file.exists(path)) return(NULL)
  fc_df  <- read_csv(path, show_col_types = FALSE)
  expiry <- as_datetime(fc_df$expiry[1])
  list(
    df         = fc_df,
    issue_time = as_datetime(fc_df$issue_time[1]),
    expiry     = expiry,
    is_stale   = is.na(expiry) || now >= expiry
  )
}

# ------------------------------------------------------------------------------
# 7. Main Forecasting & Green-Window Pipeline
# ------------------------------------------------------------------------------
run_co2_forecast <- function(horizon_hours = 24, save_outputs = TRUE) {
  prep     <- prepare_grid_series()
  grid_df  <- prep$df
  co2_msts <- prep$msts
  n_total  <- length(co2_msts)

  if (n_total < BACKTEST_MIN_TRAIN_HOURS + horizon_hours) {
    stop("Need at least ", BACKTEST_MIN_TRAIN_HOURS + horizon_hours,
         " hours of data for weekly seasonality and one back-test day; found: ", n_total)
  }

  # --- A. Multi-Seasonal STL Decomposition Export (24h & 168h components) ---
  mstl_fit <- mstl(co2_msts, robust = TRUE)
  stl_components <- tibble(
    datetime      = grid_df$datetime,
    co2_g_per_kwh = round(as.numeric(mstl_fit[, "Data"]), 2),
    trend         = round(as.numeric(mstl_fit[, "Trend"]), 2),
    season_24h    = round(as.numeric(mstl_fit[, "Seasonal24"]), 2),
    season_168h   = round(as.numeric(mstl_fit[, "Seasonal168"]), 2),
    remainder     = round(as.numeric(mstl_fit[, "Remainder"]), 2)
  )

  # --- B. Rolling-Origin Back-Test & Model Selection ---
  backtest        <- run_rolling_backtest(
    co2_vec       = as.numeric(co2_msts),
    grid_df       = grid_df,
    horizon_hours = horizon_hours
  )
  eval_metrics    <- backtest$summary
  best_model_name <- eval_metrics$model[1]
  message("Back-test over ", eval_metrics$n_days[1], " days. Best model by mean RMSE: ", best_model_name,
          " (RMSE = ", eval_metrics$RMSE[1], " gCO2/kWh, window overlap = ",
          eval_metrics$window_overlap_rate[1] * 100, "%)")
  if (eval_metrics$n_days[1] < BACKTEST_TARGET_DAYS) {
    warning("Back-test covers only ", eval_metrics$n_days[1], " days; the success criterion needs ",
            BACKTEST_TARGET_DAYS, ". Ingest more SMARD weeks (n_weeks >= 7).")
  }

  # --- C. Refit on 100% of History & Forecast Next 24 Hours ---
  # Note: reg_arima_cal needs day-ahead fc_wind_solar & fc_load covering future rows
  full_fcs <- generate_candidate_forecasts(
    train_msts = co2_msts,
    h          = horizon_hours,
    grid_df    = grid_df,
    train_end  = n_total
  )
  if (!(best_model_name %in% names(full_fcs))) {
    message("Day-ahead forecasts unavailable for future horizon; falling back to next best model.")
    best_model_name <- intersect(eval_metrics$model, names(full_fcs))[1]
  }
  winner_fc <- full_fcs[[best_model_name]]

  future_times <- seq(max(grid_df$datetime) + hours(1), by = "1 hour", length.out = horizon_hours)
  issue_ts     <- format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  expiry_ts    <- format(max(future_times) + hours(1), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")

  forecast_df <- tibble(
    datetime        = future_times,
    hour_of_day     = hour(future_times),
    day_of_week     = DAY_LABELS[wday(future_times, week_start = 1)], # locale-independent
    model_used      = best_model_name,
    forecast_co2_g  = round(pmax(15, as.numeric(winner_fc$mean)), 2),
    ci80_lower_g    = round(pmax(10, as.numeric(winner_fc$lower[, 1])), 2),
    ci80_upper_g    = round(as.numeric(winner_fc$upper[, 1]), 2),
    issue_time      = issue_ts,
    expiry          = expiry_ts
  ) %>%
    mutate(
      grid_status     = classify_grid_status(forecast_co2_g),
      clean_rank      = rank(forecast_co2_g, ties.method = "first"),
      # Mean of the 3h block starting at this hour (NA for the last two hours)
      window_3h_avg_g = round(rolling_window_mean(forecast_co2_g), 2),
      # Up to three non-overlapping windows; every hour inside a window is flagged
      green_window_id = select_green_windows(forecast_co2_g),
      is_green_window = !is.na(green_window_id)
    ) %>%
    group_by(green_window_id) %>%
    mutate(
      # "Green window" is relative (cleanest hours of the day); this column states
      # the absolute band of that window so the app never calls a high hour "green"
      window_grid_status = if_else(
        is.na(green_window_id), NA_character_, classify_grid_status(mean(forecast_co2_g))
      )
    ) %>%
    ungroup()

  if (save_outputs) {
    out_dir <- here::here("r_service", "outputs")
    dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

    write_csv(eval_metrics,   file.path(out_dir, "forecast_model_metrics.csv"))
    write_csv(backtest$daily, file.path(out_dir, "forecast_backtest_daily.csv"))
    write_csv(stl_components, file.path(out_dir, "stl_decomposition_components.csv"))
    write_csv(forecast_df,    file.path(out_dir, "co2_forecast_24h.csv"))

    message("[SUCCESS] Forecast outputs saved to: ", out_dir)
  }

  return(list(
    metrics    = eval_metrics,
    backtest   = backtest$daily,
    forecast   = forecast_df,
    components = stl_components
  ))
}

# Standalone CLI execution
if (sys.nframe() == 0) {
  res <- run_co2_forecast(horizon_hours = 24, save_outputs = TRUE)
  cat("\n--- Model Comparison (Rolling-Origin Back-Test) ---\n")
  print(res$metrics)
  cat("\n--- Next 24h Forecast & Green Windows ---\n")
  print(res$forecast %>%
          select(datetime, hour_of_day, forecast_co2_g, grid_status, green_window_id, window_grid_status),
        n = 24)
}