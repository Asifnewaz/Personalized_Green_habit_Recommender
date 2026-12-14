# ==============================================================================
# API: r_service/plumber.R
# Sprint: Sprint 3 (Home Energy Coach - R Analytics Microservice)
# Description: Thin HTTP transport & JSON serialization layer exposing the
#              endpoints specified in Proposal Table VI.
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
  list(
    status     = "ok",
    issue_time = format(snap$issue_time, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    expiry     = format(snap$expiry, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    is_stale   = snap$is_stale,
    hours      = snap$df
  )
}

#* Return up to 5 explainable habit recommendations (on-demand for onboarding/profile updates)
#* @post /recommendations
#* @serializer unboxedJSON
function(req, res) {
  profile <- tryCatch(jsonlite::fromJSON(req$postBody), error = function(e) list())
  snap    <- read_forecast_snapshot()

  # An expired forecast must not drive savings estimates; fall back to defaults
  use_snapshot <- !is.null(snap) && !snap$is_stale
  fc_summary <- if (use_snapshot) {
    list(
      usual_intensity_g      = mean(snap$df$forecast_co2_g, na.rm = TRUE),
      best_green_intensity_g = min(snap$df$window_3h_avg_g, na.rm = TRUE)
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
#* @serializer unboxedJSON
function(req, res) {
  body <- tryCatch(jsonlite::fromJSON(req$postBody), error = function(e) NULL)
  if (is.null(body) || is.null(body$checkins)) {
    res$status <- 400L
    return(list(status = "error", message = "Provide JSON body with 'checkins' array."))
  }
  checkins_df <- as_tibble(body$checkins) %>%
    mutate(week_start = as.Date(week_start))
  list(
    status = "ok",
    trends = evaluate_habit_adherence(checkins_df)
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
