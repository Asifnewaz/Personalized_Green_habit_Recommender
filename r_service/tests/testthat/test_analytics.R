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
  expect_equal(out$total_completed, 6)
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
