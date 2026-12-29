library(testthat)
library(dplyr)
library(here)

source(here::here("r_service", "R", "recommend_habits.R"))
source(here::here("r_service", "R", "adherence.R"))
source(here::here("r_service", "R", "forecast_co2.R"))
source(here::here("r_service", "R", "smard_uba_ingest.R"))

# ------------------------------------------------------------------------------
# Catalogue & recommender
# ------------------------------------------------------------------------------
test_that("Catalogue contains exactly 12 habits split 3 / 5 / 4 by type", {
  cat_df <- load_habits_catalogue()
  expect_equal(nrow(cat_df), 12)
  expect_equal(sum(cat_df$category == "timing"), 3)
  expect_equal(sum(cat_df$category == "reduction"), 5)
  expect_equal(sum(cat_df$category == "one_time"), 4)
  expect_true(all(cat_df$energy_carrier %in% c("electricity", "space_heating", "hot_water", "mixed")))
})

test_that("Recommender strictly filters out ineligible habits and returns <= 5", {
  res <- recommend_habits(list(
    household_size      = 1,
    has_washing_machine = FALSE,
    has_dishwasher      = FALSE,
    has_heating_control = FALSE,
    schedule_fit        = 0.80
  ))
  expect_lte(res$count, 5)
  ids <- res$recommendations$habit_id
  expect_false("H01" %in% ids) # requires washing_machine
  expect_false("H02" %in% ids) # requires dishwasher
  expect_false("H04" %in% ids) # requires heating control
  expect_false("H05" %in% ids) # requires heating control
  expect_false("H11" %in% ids) # requires heating control
})

full_profile_features <- function(heating_type = "gas", hot_water_type = "central") {
  load_habits_catalogue() %>%
    mutate(household_size = 3, heating_type = heating_type,
           hot_water_type = hot_water_type, user_schedule_fit = 0.8) %>%
    build_habit_features(intensity_gap_g = 100)
}

test_that("CO2 savings use one unit (kg/yr) and do not saturate the score", {
  feats <- full_profile_features()
  # Weekly laundry shifted by 100 g/kWh: 1.2 kWh * 100 g * 52 / 1000 = 6.2 kg/yr
  expect_equal(feats$est_co2_kg_year[feats$habit_id == "H01"], 6.2)
  # One-time LED: 45 kWh/yr * 344 g = 15.5 kg/yr (counted once per year)
  expect_equal(feats$est_co2_kg_year[feats$habit_id == "H09"], 15.5)
  expect_true(all(feats$co2_norm > 0 & feats$co2_norm <= 1))
  # Scores must still separate habits instead of all hitting the cap
  expect_gt(length(unique(round(feats$co2_norm, 3))), 8)
  expect_lt(sum(feats$co2_norm == 1), 3)
})

test_that("Heating habits follow the heating type, not the electricity factor", {
  gas      <- full_profile_features("gas")
  electric <- full_profile_features("electric")
  h04_gas  <- gas$est_co2_kg_year[gas$habit_id == "H04"]
  h04_el   <- electric$est_co2_kg_year[electric$habit_id == "H04"]
  expect_equal(h04_gas, round(1.8 * 201 * 365 / 1000, 1))
  expect_gt(h04_el, h04_gas)
  # Standby (electricity) is unaffected by the heating type
  expect_equal(gas$est_co2_kg_year[gas$habit_id == "H08"],
               electric$est_co2_kg_year[electric$habit_id == "H08"])
  # Hot water from an electric boiler uses the grid factor
  boiler <- full_profile_features("gas", "electric_boiler")
  expect_gt(boiler$est_co2_kg_year[boiler$habit_id == "H07"],
            gas$est_co2_kg_year[gas$habit_id == "H07"])
})

# ------------------------------------------------------------------------------
# Adherence
# ------------------------------------------------------------------------------
test_that("Adherence rule handles duplicates, forming, stable, and at_risk states", {
  checkins <- tibble(
    user_id = rep("u1", 4),
    habit_id = rep("H01", 4),
    week_start = as.Date(c("2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23")),
    due_opportunities = c(2, 2, 2, 2),
    # Week 1 has 5 check-ins for 2 due -> capped at 2. The last three weeks are
    # 100%, 100%, 0%, so the habit is not stable; the last two average 50% -> at_risk
    completed_opportunities = c(5, 2, 2, 0)
  )
  out <- evaluate_habit_adherence(checkins)
  expect_equal(object = out$weeks_tracked, expected = 4L)
  expect_equal(object = out$rolling_2wk_rate, expected = 0.5)
  expect_equal(out$status, "at_risk")
  expect_equal(out$prompt_action, "resume")
})

# ------------------------------------------------------------------------------
# SMARD ingest, grid status, green windows, staleness
# ------------------------------------------------------------------------------
test_that("SMARD filter IDs match the official SMARD source list", {
  lk <- smard_uba_lookup
  expect_equal(lk$source_name[lk$filter_id == 1223L], "lignite")
  expect_equal(lk$source_name[lk$filter_id == 1227L], "other_conventional")
  expect_equal(lk$category[lk$filter_id == 1227L], "fossil")
  expect_equal(lk$source_name[lk$filter_id == 1228L], "other_renewables")
  expect_equal(lk$category[lk$filter_id == 1228L], "renewable")
  expect_false(any(duplicated(lk$filter_id)))
})

test_that("Grid status bands are shared and consistent at the boundaries", {
  expect_equal(classify_grid_status(c(249.9, 250, 400, 400.1, NA)),
               c("green", "moderate", "moderate", "high", NA))
})

test_that("Green windows are 3 hours long and never overlap", {
  co2 <- c(500, 300, 290, 280, 295, 500, 500, 200, 210, 220, 500, 500,
           500, 350, 340, 330, 500, 500, 500, 500, 500, 500, 500, 500)
  ids <- select_green_windows(co2)
  expect_equal(sort(unique(na.omit(ids))), 1:3)
  expect_true(all(table(ids) == 3))
  expect_equal(which(ids == 1), 8:10)   # cleanest block
  expect_equal(which(ids == 2), 3:5)    # mean 288.3, beats 2:4 (290) and does not overlap 8:10
  expect_equal(which(ids == 3), 14:16)
})

test_that("Forecast staleness is decided when the snapshot is read", {
  tmp <- tempfile(fileext = ".csv")
  readr::write_csv(tibble(
    datetime = "2026-11-30T10:00:00Z", forecast_co2_g = 400, window_3h_avg_g = 380,
    issue_time = "2026-11-29T22:00:00Z", expiry = "2026-11-30T22:00:00Z"
  ), tmp)
  fresh <- read_forecast_snapshot(tmp, now = as.POSIXct("2026-11-30 12:00:00", tz = "UTC"))
  stale <- read_forecast_snapshot(tmp, now = as.POSIXct("2026-12-01 08:00:00", tz = "UTC"))
  expect_false(fresh$is_stale)
  expect_true(stale$is_stale)
  expect_null(read_forecast_snapshot(file.path(tempdir(), "does_not_exist.csv")))
})
test_that("precision_at_k computes top-k relevant fraction accurately", {
  expect_equal(precision_at_k(c("H01", "H02", "H03", "H04", "H05"), c("H02", "H05", "H09"), k = 5), 0.4)
  expect_equal(precision_at_k(character(0), c("H01"), k = 5), 0.0)
  expect_error(precision_at_k(c("H01"), c("H01"), k = 0))
})

test_that("evaluate_precision_at_k aggregates per-respondent Precision@K", {
  eval_df <- tibble(
    respondent_id       = c(rep("r1", 6), rep("r2", 6)),
    habit_id            = rep(sprintf("H%02d", 1:6), 2),
    rating              = c(5, 4, 2, 5, 1, 3,   2, 5, 4, 2, 4, 1),
    predicted_relevance = c(0.9, 0.8, 0.7, 0.6, 0.5, 0.4,  0.2, 0.95, 0.85, 0.3, 0.75, 0.1)
  )
  res <- evaluate_precision_at_k(eval_df, k = 5, relevant_threshold = 4)
  expect_equal(res$k, 5L)
  expect_equal(res$n_users, 2L)
  # r1 top-5 has H01, H02, H04 relevant (3/5 = 0.6); r2 top-5 has H02, H03, H05 relevant (3/5 = 0.6)
  expect_equal(res$mean_precision, 0.6)
  expect_equal(nrow(res$by_user), 2L)

  empty_res <- evaluate_precision_at_k(tibble(), k = 5)
  expect_equal(empty_res$n_users, 0L)
  expect_true(is.na(empty_res$mean_precision))
})

test_that("generate_candidate_forecasts runs reg_arima_cal when day-ahead xreg columns exist", {
  set.seed(123)
  n_tr <- 360L
  h    <- 24L
  n_all <- n_tr + h
  dts  <- seq(as.POSIXct("2026-11-01 00:00:00", tz = "Europe/Berlin"), by = "1 hour", length.out = n_all)
  hr   <- lubridate::hour(dts)

  fc_load       <- 45000 + 8000 * sin(2 * pi * hr / 24) + rnorm(n_all, 0, 500)
  fc_wind_solar <- pmax(1000, 15000 + 6000 * cos(2 * pi * (hr - 13) / 24) + rnorm(n_all, 0, 800))
  co2           <- 520 - 300 * (fc_wind_solar / fc_load) + rnorm(n_all, 0, 10)

  grid_df <- tibble(
    datetime      = dts,
    co2_g_per_kwh = co2,
    fc_wind_solar = fc_wind_solar,
    fc_load       = fc_load
  )
  train_msts <- forecast::msts(co2[1:n_tr], seasonal.periods = c(24, 168))

  fcs <- generate_candidate_forecasts(
    train_msts = train_msts,
    h          = h,
    grid_df    = grid_df,
    train_end  = n_tr
  )

  expect_true("reg_arima_cal" %in% names(fcs))
  expect_equal(length(fcs$reg_arima_cal$mean), h)
  expect_false(any(is.na(fcs$reg_arima_cal$mean)))
})
