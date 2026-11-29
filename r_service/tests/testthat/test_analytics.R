library(testthat)
library(dplyr)
library(here)

source(here::here("r_service", "R", "recommend_habits.R"))
source(here::here("r_service", "R", "adherence.R"))

test_that("Catalogue contains exact 12 habits from Proposal Table VII", {
  cat_df <- load_habits_catalogue()
  expect_equal(nrow(cat_df), 12)
  expect_equal(sum(cat_df$category == "timing"), 3)
  expect_equal(sum(cat_df$category == "reduction"), 5)
  expect_equal(sum(cat_df$category == "one_time"), 4)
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

test_that("Adherence rule handles duplicates, forming, stable, and at_risk states", {
  checkins <- tibble(
    user_id = rep("u1", 4),
    habit_id = rep("H01", 4),
    week_start = as.Date(c("2026-11-02", "2026-11-09", "2026-11-16", "2026-11-23")),
    due_opportunities = c(2, 2, 2, 2),
    # Week 1 has 5 checkins for 2 due -> capped at 2 (100%); Weeks 1-3 >= 70% -> stable; Week 4 drops to 0% -> at_risk
    completed_opportunities = c(5, 2, 2, 0)
  )
  out <- evaluate_habit_adherence(checkins)
  expect_equal(out$total_completed, 6)
  expect_equal(out$status, "at_risk")
  expect_equal(out$prompt_action, "resume")
})