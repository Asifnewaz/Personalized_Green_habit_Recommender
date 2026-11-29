library(dplyr)
library(tidyr)
library(jsonlite)
library(here)

# Documented hand-set weights (Table VI fallback before 30-respondent survey closes)
HAND_WEIGHTS <- list(
  intercept     = -0.40,
  co2_norm      =  1.35,
  ease_norm     =  0.90,
  schedule_fit  =  0.80,
  wg_bonus      =  0.45
)

UBA_2025_FACTOR_G_KWH <- 344.0

#' Load the 12-habit catalogue
load_habits_catalogue <- function(path = here("r_service", "data", "habits_catalogue.csv")) {
  read.csv(path, stringsAsFactors = FALSE) %>%
    mutate(req_heating_control = as.logical(req_heating_control))
}

#' Train logistic regression relevance model on habit-relevance survey ratings (Section V.B)
#' @param survey_df Data frame with profile features, habit features, and rating (1-5)
train_relevance_glm <- function(survey_df,
                                model_out = here("r_service", "models", "relevance_glm.rds")) {
  train_data <- survey_df %>%
    mutate(
      is_relevant = as.integer(rating >= 4),
      ease_norm = (4 - effort_level) / 3,
      co2_norm = pmin(est_co2_saving_g / 500, 1.0),
      wg_bonus = as.integer(household_size >= 2 & habit_id == "H12")
    )

  fit <- stats::glm(
    is_relevant ~ co2_norm + ease_norm + schedule_fit + wg_bonus,
    data = train_data,
    family = stats::binomial(link = "logit")
  )

  dir.create(dirname(model_out), recursive = TRUE, showWarnings = FALSE)
  saveRDS(fit, model_out)
  invisible(fit)
}

#' Generate up to 5 explainable habit recommendations for a user profile
#' @param profile Named list: household_size, has_washing_machine, has_dishwasher,
#'   has_heating_control, schedule_fit (0-1), completed_habits (character vector),
#'   dismissed_habits (character vector)
#' @param forecast_summary Optional list with usual_intensity_g and best_green_intensity_g
recommend_habits <- function(
    profile,
    forecast_summary = list(usual_intensity_g = 420, best_green_intensity_g = 210),
    catalogue = load_habits_catalogue(),
    model_path = here("r_service", "models", "relevance_glm.rds"),
    top_n = 5
) {
  # Default safe values for optional profile fields
  household_size      <- profile$household_size %||% 2
  has_washing_machine <- isTRUE(profile$has_washing_machine)
  has_dishwasher      <- isTRUE(profile$has_dishwasher)
  has_heating_control <- isTRUE(profile$has_heating_control)
  schedule_fit        <- profile$schedule_fit %||% 0.75
  completed_habits    <- profile$completed_habits %||% character(0)
  dismissed_habits    <- profile$dismissed_habits %||% character(0)

  # 1. Rule-based prerequisite & exclusion filter
  eligible <- catalogue %>%
    filter(
      !(habit_id %in% completed_habits),
      !(habit_id %in% dismissed_habits),
      req_appliance == "none" |
        (req_appliance == "washing_machine" & has_washing_machine) |
        (req_appliance == "dishwasher" & has_dishwasher),
      !req_heating_control | has_heating_control
    )

  if (nrow(eligible) == 0) {
    return(list(
      model_source = "none",
      count = 0,
      recommendations = list()
    ))
  }

  # 2. Compute features & estimated CO2 difference (timing vs reduction/one-time)
  intensity_gap <- max(
    0,
    (forecast_summary$usual_intensity_g %||% 420) -
      (forecast_summary$best_green_intensity_g %||% 210)
  )

  scored <- eligible %>%
    mutate(
      est_co2_saving_g = case_when(
        category == "timing" ~ round(energy_kwh_per_action * intensity_gap, 1),
        category == "reduction" ~ round(energy_kwh_per_action * UBA_2025_FACTOR_G_KWH, 1),
        TRUE ~ round(energy_kwh_per_action * UBA_2025_FACTOR_G_KWH, 1)
      ),
      ease_norm = (4 - effort_level) / 3,
      co2_norm = pmin(est_co2_saving_g / 500, 1.0),
      schedule_fit = ifelse(category == "timing", schedule_fit, 0.85),
      wg_bonus = as.integer(household_size >= 2 & habit_id == "H12")
    )

  # 3. Predict relevance probability using learned GLM if available, else hand-set weights
  if (file.exists(model_path)) {
    glm_fit <- readRDS(model_path)
    scored$predicted_relevance <- as.numeric(
      stats::predict(glm_fit, newdata = scored, type = "response")
    )
    model_source <- "survey_logistic_regression"
  } else {
    logit <- HAND_WEIGHTS$intercept +
      HAND_WEIGHTS$co2_norm * scored$co2_norm +
      HAND_WEIGHTS$ease_norm * scored$ease_norm +
      HAND_WEIGHTS$schedule_fit * scored$schedule_fit +
      HAND_WEIGHTS$wg_bonus * scored$wg_bonus
    scored$predicted_relevance <- round(1 / (1 + exp(-logit)), 3)
    model_source <- "hand_set_weights_fallback"
  }

  # 4. Generate "why this" explanation and return top N
  ranked <- scored %>%
    arrange(desc(predicted_relevance), desc(est_co2_saving_g)) %>%
    slice_head(n = top_n) %>%
    mutate(
      why_this = case_when(
        category == "timing" ~ paste0(
          "Matches your available appliance and saves ~", est_co2_saving_g,
          " g CO2 (estimated) by shifting to tomorrow's green window."
        ),
        wg_bonus == 1 ~ paste0(
          "Ideal for your ", household_size,
          "-person WG to coordinate shared heating and appliance habits."
        ),
        effort_level == 1 ~ paste0(
          "Low-effort action saving ~", est_co2_saving_g,
          " g CO2 (estimated) per ", ifelse(frequency == "once", "year.", "day.")
        ),
        TRUE ~ paste0(
          "High impact for your flat setup: ~", est_co2_saving_g,
          " g CO2 (estimated) per ", ifelse(frequency == "once", "year.", "day.")
        )
      )
    ) %>%
    select(
      habit_id, habit_name, category, frequency, effort_level,
      est_co2_saving_g, predicted_relevance, why_this, source_ref
    )

  list(
    model_source = model_source,
    count = nrow(ranked),
    recommendations = ranked
  )
}

`%||%` <- function(x, y) if (is.null(x) || length(x) == 0) y else x