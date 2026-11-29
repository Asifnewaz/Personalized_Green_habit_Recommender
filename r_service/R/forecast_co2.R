# ==============================================================================
# Module: r_service/R/forecast_co2.R
# Sprint: Sprint 3 (Home Energy Coach - R Analytics Engine)
# Description: Multi-seasonal STL decomposition (24h + 168h), a rolling-origin
#              back-test of STL+ETS, Harmonic ARIMA and seasonal naive, and a
#              24-hour forecast of German grid CO2 intensity with up to three
#              non-overlapping 3-hour green windows.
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

  co2_msts <- msts(full_grid$co2_g_per_kwh, seasonal.periods = c(24, 168))

  return(list(df = full_grid, msts = co2_msts))
}

# ------------------------------------------------------------------------------
# 2. Fit & Forecast Candidate Models (STL+ETS, Harmonic ARIMA, SNAIVE)
# ------------------------------------------------------------------------------
generate_candidate_forecasts <- function(train_msts, h = 24) {
  # Model 1: Multi-Seasonal STL Decomposition + ETS on seasonally adjusted series
  fc_stl_ets <- stlf(train_msts, method = "ets", h = h, level = 80, robust = TRUE)

  # Model 2: Dynamic Harmonic Regression (24h & 168h Fourier terms) + Auto-ARIMA
  xreg_train <- fourier(train_msts, K = c(4, 3))
  xreg_fut   <- fourier(train_msts, K = c(4, 3), h = h)
  fit_arima  <- auto.arima(train_msts, xreg = xreg_train, seasonal = FALSE, stepwise = TRUE, approximation = TRUE)
  fc_arima   <- forecast(fit_arima, xreg = xreg_fut, h = h, level = 80)

  # Model 3: 24-Hour Seasonal Naive Baseline
  ts_24h     <- ts(as.numeric(train_msts), frequency = 24)
  fc_snaive  <- snaive(ts_24h, h = h, level = 80)

  return(list(
    stl_ets        = fc_stl_ets,
    harmonic_arima = fc_arima,
    snaive_24h     = fc_snaive
  ))
}

# ------------------------------------------------------------------------------
# 3. Green-Window Helpers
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
# 4. Rolling-Origin Back-Test (one 24h block per origin)
# ------------------------------------------------------------------------------
#' Re-fits every candidate model at each origin and scores the next 24 hours.
#' Also checks whether the forecast's cleanest 3h window overlaps the actual one.
run_rolling_backtest <- function(co2_vec,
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

  daily <- bind_rows(lapply(origins, function(train_end) {
    train_msts   <- msts(co2_vec[1:train_end], seasonal.periods = c(24, 168))
    actual       <- co2_vec[(train_end + 1):(train_end + horizon_hours)]
    actual_start <- best_window_start(actual)
    fcs          <- generate_candidate_forecasts(train_msts, h = horizon_hours)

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
# 5. Forecast Snapshot Reader (staleness is decided at read time)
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
# 6. Main Forecasting & Green-Window Pipeline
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
  backtest        <- run_rolling_backtest(as.numeric(co2_msts), horizon_hours = horizon_hours)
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
  full_fcs  <- generate_candidate_forecasts(co2_msts, h = horizon_hours)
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
