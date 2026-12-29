# ==============================================================================
# API: r_service/plumber.R
# Sprint: Sprint 3 (Home Energy Coach - R Analytics Microservice)
# Description: Thin HTTP transport & JSON serialization layer exposing the
#              endpoints specified in Proposal Table VI and middleware contract.
# ==============================================================================

library(plumber)
library(jsonlite)
library(readr)
library(dplyr)
library(here)

source(here::here("r_service", "R", "nightly_batch.R"))
source(here::here("r_service", "R", "recommend_habits.R"))
source(here::here("r_service", "R", "adherence.R"))

#* @apiTitle Home Energy Coach - R Analytics Microservice
#* @apiDescription Decoupled R batch analytics engine (SMARD+UBA ingestion, time-series CO2 forecasting, habit recommendations, and adherence tracking). The running R version is reported by GET /health.

#* Health check endpoint for Docker / FastAPI readiness probes
#* @get /health
#* @serializer unboxedJSON
function() {
  list(
    status    = "healthy",
    service   = "hec-r-analytics",
    r_version = paste(R.version$major, R.version$minor, sep = "."),
    timestamp = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")
  )
}

#* Trigger the nightly analytics batch pipeline
#* @param n_weeks:int Number of historical SMARD weeks to ingest (default: 7, gives a 4-week back-test)
#* @param horizon_hours:int Forecast horizon in hours (default: 24)
#* @param top_n:int Top recommendations per user (default: 5)
#* @post /jobs/nightly
#* @serializer unboxedJSON
function(res, n_weeks = 7, horizon_hours = 24, top_n = 5) {
  tryCatch({
    result <- execute_nightly_batch(
      n_weeks       = as.integer(n_weeks),
      horizon_hours = as.integer(horizon_hours),
      top_n         = as.integer(top_n)
    )
    res$status <- 200L
    if (is.list(result) && is.null(result$status)) {
      result$status <- "ok"
    }
    return(result)
  }, error = function(e) {
    res$status <- 500L
    list(status = "error", message = conditionMessage(e))
  })
}

#* Return stored next-day hourly CO2 forecast and up to three 3-hour green windows
#* @get /green-hours
#* @serializer unboxedJSON
function(res) {
  snap <- read_forecast_snapshot()
  if (is.null(snap)) {
    res$status <- 404L
    return(list(status = "unavailable", message = "No forecast snapshot found; run POST /jobs/nightly first."))
  }

  hours_df <- snap$df
  expected_cols <- c("datetime", "forecast_co2_g", "green_window_id", "window_grid_status")
  if (is.data.frame(hours_df) && all(expected_cols %in% names(hours_df))) {
    hours_df <- hours_df %>% select(all_of(expected_cols))
  }

  list(
    status     = "ok",
    issue_time = format(snap$issue_time, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    expiry     = format(snap$expiry, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    is_stale   = isTRUE(snap$is_stale),
    hours      = hours_df
  )
}

#* Return up to 5 explainable habit recommendations (on-demand for onboarding/profile updates)
#* @post /recommendations
#* @parser text
#* @serializer unboxedJSON
function(req, res) {
  raw_body <- req$postBody %||% ""
  profile <- if (nzchar(trimws(raw_body))) {
    tryCatch(
      jsonlite::fromJSON(raw_body, simplifyVector = TRUE),
      error = function(e) {
        res$status <- 400L
        stop(paste("Invalid JSON payload:", conditionMessage(e)), call. = FALSE)
      }
    )
  } else {
    list()
  }

  if (res$status == 400L) {
    return(list(status = "error", message = "Malformed JSON request body."))
  }

  if (!is.list(profile)) {
    profile <- list()
  }

  snap <- read_forecast_snapshot()

  # An expired forecast must not drive savings estimates; fall back to defaults
  use_snapshot <- !is.null(snap) && !isTRUE(snap$is_stale)
  fc_summary <- if (use_snapshot && is.data.frame(snap$df) && "forecast_co2_g" %in% names(snap$df)) {
    window_col <- if ("window_3h_avg_g" %in% names(snap$df)) {
      min(snap$df$window_3h_avg_g, na.rm = TRUE)
    } else {
      min(snap$df$forecast_co2_g, na.rm = TRUE)
    }
    list(
      usual_intensity_g      = mean(snap$df$forecast_co2_g, na.rm = TRUE),
      best_green_intensity_g = window_col
    )
  } else {
    list(usual_intensity_g = 420, best_green_intensity_g = 210)
  }

  out <- recommend_habits(profile = profile, forecast_summary = fc_summary, top_n = 5)
  out$forecast_source <- if (use_snapshot) "latest_forecast" else "default_intensities"
  out
}

#* Return opportunity-based habit adherence status (forming, stable, at_risk)
#* @post /habit-trends
#* @parser text
#* @serializer unboxedJSON
function(req, res) {
  raw_body <- req$postBody %||% ""
  if (!nzchar(trimws(raw_body))) {
    res$status <- 400L
    return(list(status = "error", message = "Provide JSON body with 'checkins' array."))
  }

  body <- tryCatch(
    jsonlite::fromJSON(raw_body, simplifyVector = TRUE),
    error = function(e) NULL
  )

  if (is.null(body) || is.null(body$checkins)) {
    res$status <- 400L
    return(list(status = "error", message = "Provide JSON body with 'checkins' array."))
  }

  checkins_raw <- body$checkins
  if (length(checkins_raw) == 0 || (is.data.frame(checkins_raw) && nrow(checkins_raw) == 0)) {
    return(list(status = "ok", trends = list()))
  }

  checkins_df <- as_tibble(checkins_raw)
  required_cols <- c("user_id", "habit_id", "week_start", "due_opportunities", "completed_opportunities")
  if (!all(required_cols %in% names(checkins_df))) {
    res$status <- 400L
    return(list(
      status = "error",
      message = paste("Missing required checkins fields:", paste(setdiff(required_cols, names(checkins_df)), collapse = ", "))
    ))
  }

  checkins_df <- checkins_df %>%
    mutate(week_start = as.Date(week_start))

  trends_out <- evaluate_habit_adherence(checkins_df)
  list(
    status = "ok",
    trends = if (nrow(trends_out) == 0) list() else trends_out
  )
}

#* Return stored forecast back-test metrics (MAE, RMSE, MAPE, green-window overlap)
#* @get /evaluation
#* @serializer unboxedJSON
function(res) {
  metrics_path <- here::here("r_service", "outputs", "forecast_model_metrics.csv")
  if (!file.exists(metrics_path)) {
    res$status <- 404L
    return(list(status = "unavailable", message = "No evaluation metrics found; run POST /jobs/nightly first."))
  }
  list(
    status           = "ok",
    forecast_metrics = read_csv(metrics_path, show_col_types = FALSE)
  )
}