# ==============================================================================
# Module: r_service/R/nightly_batch.R
# Sprint: Sprint 3 (Home Energy Coach - R Analytics Engine)
# Description: End-to-end nightly batch orchestrator invoked by plumber.R
#              (and CLI/cron). Executes SMARD+UBA ingestion, grid CO2
#              forecasting, and updates the 12-habit relevance model if survey
#              data is available.
# ==============================================================================

suppressPackageStartupMessages({
  library(here)
  library(lubridate)
  library(readr)
  library(dplyr)
})

source(here::here("r_service", "R", "smard_uba_ingest.R"),   local = TRUE)
source(here::here("r_service", "R", "forecast_co2.R"),       local = TRUE)
source(here::here("r_service", "R", "recommend_habits.R"),   local = TRUE)
source(here::here("r_service", "R", "adherence.R"),          local = TRUE)
source(here::here("r_service", "R", "retrain_from_survey.R"), local = TRUE)

execute_nightly_batch <- function(n_weeks = 7, horizon_hours = 48, top_n = 5) {
  started_at <- Sys.time()
  message("=== [HEC Nightly Batch] Started at ", format(started_at, "%Y-%m-%d %H:%M:%S %Z"), " ===")

  # Step 1: Ingest hourly German electricity mix from SMARD & weight by UBA gCO2/kWh
  grid_df <- ingest_smard_uba_series(n_weeks = n_weeks, save_csv = TRUE)

  # Step 2: Rolling back-test of STL+ETS vs Harmonic ARIMA vs SNAIVE, then forecast
  fc_res <- run_co2_forecast(horizon_hours = horizon_hours, save_outputs = TRUE)

  # Step 3: Refit logistic regression relevance model if >= 30 survey responses exist
  raw_survey_path  <- here::here("r_service", "data", "Home Energy Habits Survey.csv")
  long_survey_path <- here::here("r_service", "data", "habit_survey_responses.csv")
  model_out_path   <- here::here("r_service", "models", "relevance_glm.rds")

  survey_df <- NULL
  if (file.exists(raw_survey_path)) {
    survey_df <- prepare_survey_long(
      survey_path    = raw_survey_path,
      catalogue_path = here::here("r_service", "data", "habits_catalogue.csv")
    )
  } else if (file.exists(long_survey_path)) {
    survey_df <- read_csv(long_survey_path, show_col_types = FALSE)
  }

  if (!is.null(survey_df) && length(unique(survey_df$respondent_id)) >= 30) {
    fit_clean_relevance_glm(
      survey_df = survey_df,
      catalogue = load_habits_catalogue(here::here("r_service", "data", "habits_catalogue.csv")),
      model_out = model_out_path
    )
    recommender_mode <- "survey_logistic_regression"
  } else {
    recommender_mode <- "hand_set_weights_fallback"
  }

  # Smoke-test recommendation scoring on standard WG profile with latest forecast
  fc_summary <- list(
    usual_intensity_g      = mean(fc_res$forecast$forecast_co2_g, na.rm = TRUE),
    best_green_intensity_g = min(fc_res$forecast$window_3h_avg_g, na.rm = TRUE)
  )
  sample_rec <- recommend_habits(
    profile = list(
      household_size      = 3,
      has_washing_machine = TRUE,
      has_dishwasher      = TRUE,
      has_heating_control = TRUE,
      schedule_fit        = 0.85
    ),
    forecast_summary = fc_summary,
    top_n = top_n
  )

  finished_at <- Sys.time()
  duration_sec <- round(as.numeric(difftime(finished_at, started_at, units = "secs")), 2)

  message("=== [HEC Nightly Batch] Completed in ", duration_sec, "s ===")

  list(
    status                 = "success",
    started_at             = format(started_at, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    finished_at            = format(finished_at, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    duration_seconds       = duration_sec,
    smard_hours_ingested   = nrow(grid_df),
    winning_forecast_model = fc_res$metrics$model[1],
    forecast_rmse_gco2     = fc_res$metrics$RMSE[1],
    backtest_days          = fc_res$metrics$n_days[1],
    window_overlap_rate    = fc_res$metrics$window_overlap_rate[1],
    meets_overlap_target   = fc_res$metrics$meets_overlap_target[1],
    green_windows_next_24h = length(unique(na.omit(fc_res$forecast$green_window_id))),
    recommender_mode       = recommender_mode,
    catalogue_size         = nrow(load_habits_catalogue()),
    sample_top_habit       = sample_rec$recommendations$habit_id[1]
  )
}

if (sys.nframe() == 0) {
  summary_payload <- execute_nightly_batch()
  cat("\n--- Batch Summary Payload ---\n")
  print(summary_payload)
}