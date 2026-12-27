# ==============================================================================
# Module: r_service/R/recommend_habits.R
# Description: 12-habit recommender. Filters habits by hard prerequisites,
#              estimates each habit's CO2 saving in one common unit
#              (kg CO2 per year), ranks them with a logistic-regression
#              relevance model (hand-set weights until >= 30 survey responses),
#              and provides Precision@K evaluation helpers.
# ==============================================================================

library(dplyr)
library(tidyr)
library(jsonlite)
library(here)

`%||%` <- function(x, y) if (is.null(x) || length(x) == 0) y else x

# Hand-set weights used until the habit-relevance survey has >= 30 respondents
HAND_WEIGHTS <- list(
  intercept     = -0.40,
  co2_norm      =  1.35,
  ease_norm     =  0.90,
  schedule_fit  =  0.80,
  wg_bonus      =  0.45
)

# ------------------------------------------------------------------------------
# Emission factors (g CO2 per kWh of final energy)
# ------------------------------------------------------------------------------
# Electricity: UBA estimate of the German electricity mix, 2025.
UBA_2025_FACTOR_G_KWH <- 344.0
# Heat supply by heating type. Gas = UBA CO2 factor for natural gas
# (55.9 t CO2/TJ, combustion only). District heating varies a lot by network;
# 280 is an approximate German average and should be replaced with the factor
# of the local network if known.
HEAT_FACTOR_G_KWH <- c(
  gas      = 201.0,
  district = 280.0,
  electric = UBA_2025_FACTOR_G_KWH
)
DEFAULT_HEATING_TYPE   <- "gas"
DEFAULT_HOT_WATER_TYPE <- "central"

# Actions per year for each catalogue frequency. One-time habits already store
# their saving as annual kWh, so they count once per year.
ACTIONS_PER_YEAR <- c(daily = 365, weekly = 52, once = 1)

# Annual saving (kg CO2/yr) that maps to co2_norm = 1. A log scale keeps small
# savings (load shifting, a few kg/yr) visible next to heating habits
# (100+ kg/yr) instead of saturating everything at the cap.
CO2_NORM_REF_KG_YEAR <- 200

#' Load the 12-habit catalogue
load_habits_catalogue <- function(path = here("r_service", "data", "habits_catalogue.csv")) {
  read.csv(path, stringsAsFactors = FALSE) %>%
    mutate(req_heating_control = as.logical(req_heating_control))
}

#' Emission factor (g CO2/kWh) for each habit row, given the user's heating setup
emission_factor_g_kwh <- function(energy_carrier, heating_type, hot_water_type) {
  heating_type   <- ifelse(heating_type %in% names(HEAT_FACTOR_G_KWH), heating_type, DEFAULT_HEATING_TYPE)
  heat_factor    <- unname(HEAT_FACTOR_G_KWH[heating_type])
  # Central hot water comes from the building heating; an electric boiler uses grid power
  water_factor   <- ifelse(hot_water_type == "electric_boiler", UBA_2025_FACTOR_G_KWH, heat_factor)

  case_when(
    energy_carrier == "electricity"   ~ UBA_2025_FACTOR_G_KWH,
    energy_carrier == "space_heating" ~ heat_factor,
    energy_carrier == "hot_water"     ~ water_factor,
    energy_carrier == "mixed"         ~ (heat_factor + UBA_2025_FACTOR_G_KWH) / 2,
    TRUE                              ~ UBA_2025_FACTOR_G_KWH
  )
}

#' Map an annual saving (kg CO2/yr) onto 0-1 with a log scale
normalise_co2 <- function(co2_kg_year) {
  pmin(log1p(pmax(co2_kg_year, 0)) / log1p(CO2_NORM_REF_KG_YEAR), 1.0)
}

#' Build model features for (profile x habit) rows
#' @param df Rows containing catalogue columns plus household_size, heating_type,
#'   hot_water_type and user_schedule_fit
#' @param intensity_gap_g Usual minus green-window grid intensity (g CO2/kWh)
build_habit_features <- function(df, intensity_gap_g) {
  df %>%
    mutate(
      factor_g_kwh    = emission_factor_g_kwh(energy_carrier, heating_type, hot_water_type),
      # Timing habits do not save energy, they move it to cleaner hours
      g_per_action    = if_else(
        category == "timing",
        energy_kwh_per_action * intensity_gap_g,
        energy_kwh_per_action * factor_g_kwh
      ),
      est_co2_kg_year = round(g_per_action * unname(ACTIONS_PER_YEAR[frequency]) / 1000, 1),
      co2_norm        = normalise_co2(est_co2_kg_year),
      ease_norm       = (4 - effort_level) / 3,
      schedule_fit    = if_else(category == "timing", user_schedule_fit, 0.85),
      wg_bonus        = as.integer(household_size >= 2 & habit_id == "H12")
    )
}

#' Train the logistic-regression relevance model on habit-relevance survey ratings
#' @param survey_df One row per (respondent, habit): respondent_id, habit_id,
#'   rating (1-5), household_size, schedule_fit, optional heating_type and
#'   hot_water_type
train_relevance_glm <- function(survey_df,
                                catalogue = load_habits_catalogue(),
                                intensity_gap_g = 210,
                                model_out = here("r_service", "models", "relevance_glm.rds")) {
  if (!"heating_type" %in% names(survey_df))   survey_df$heating_type   <- DEFAULT_HEATING_TYPE
  if (!"hot_water_type" %in% names(survey_df)) survey_df$hot_water_type <- DEFAULT_HOT_WATER_TYPE

  train_data <- survey_df %>%
    rename(user_schedule_fit = schedule_fit) %>%
    inner_join(catalogue, by = "habit_id") %>%
    build_habit_features(intensity_gap_g = intensity_gap_g) %>%
    mutate(is_relevant = as.integer(rating >= 4))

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
#'   has_heating_control, heating_type (gas/district/electric),
#'   hot_water_type (central/electric_boiler), schedule_fit (0-1),
#'   completed_habits, dismissed_habits (character vectors)
#' @param forecast_summary List with usual_intensity_g and best_green_intensity_g
recommend_habits <- function(
    profile,
    forecast_summary = list(usual_intensity_g = 420, best_green_intensity_g = 210),
    catalogue = load_habits_catalogue(),
    model_path = here("r_service", "models", "relevance_glm.rds"),
    top_n = 5
) {
  household_size      <- profile$household_size %||% 2
  has_washing_machine <- isTRUE(profile$has_washing_machine)
  has_dishwasher      <- isTRUE(profile$has_dishwasher)
  has_heating_control <- isTRUE(profile$has_heating_control)
  heating_type        <- profile$heating_type %||% DEFAULT_HEATING_TYPE
  hot_water_type      <- profile$hot_water_type %||% DEFAULT_HOT_WATER_TYPE
  user_schedule_fit   <- profile$schedule_fit %||% 0.75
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
    return(list(model_source = "none", count = 0, recommendations = list()))
  }

  # 2. Features, with every saving expressed in kg CO2 per year
  intensity_gap_g <- max(
    0,
    (forecast_summary$usual_intensity_g %||% 420) -
      (forecast_summary$best_green_intensity_g %||% 210)
  )

  scored <- eligible %>%
    mutate(
      household_size    = household_size,
      heating_type      = heating_type,
      hot_water_type    = hot_water_type,
      user_schedule_fit = user_schedule_fit
    ) %>%
    build_habit_features(intensity_gap_g = intensity_gap_g)

  # 3. Relevance probability: learned GLM if available, else hand-set weights
  if (file.exists(model_path)) {
    glm_fit <- readRDS(model_path)
    scored$predicted_relevance <- round(as.numeric(
      stats::predict(glm_fit, newdata = scored, type = "response")
    ), 3)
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

  # 4. "Why this" explanation and top N
  ranked <- scored %>%
    arrange(desc(predicted_relevance), desc(est_co2_kg_year)) %>%
    slice_head(n = top_n) %>%
    mutate(
      why_this = case_when(
        category == "timing" ~ paste0(
          "Moving this to tomorrow's green window saves ~", est_co2_kg_year,
          " kg CO2 per year (estimated) without using less energy."
        ),
        wg_bonus == 1 ~ paste0(
          "Ideal for your ", household_size,
          "-person WG: ~", est_co2_kg_year, " kg CO2 per year (estimated) from shared rules."
        ),
        effort_level == 1 ~ paste0(
          "Low-effort action saving ~", est_co2_kg_year, " kg CO2 per year (estimated)."
        ),
        TRUE ~ paste0(
          "High impact for your flat setup: ~", est_co2_kg_year, " kg CO2 per year (estimated)."
        )
      )
    ) %>%
    select(
      habit_id, habit_name, category, frequency, effort_level,
      est_co2_kg_year, predicted_relevance, why_this, source_ref
    )

  list(
    model_source = model_source,
    count = nrow(ranked),
    recommendations = ranked
  )
}

#' Precision@K for an ordered vector of recommended habit IDs
#' @param recommended_ids Character vector of recommended habit IDs in rank order
#' @param relevant_ids Character vector of ground-truth relevant habit IDs
#' @param k Top-K cutoff (default: 5)
precision_at_k <- function(recommended_ids, relevant_ids, k = 5L) {
  k <- as.integer(k)
  if (is.na(k) || k <= 0L) {
    stop("'k' must be a positive integer.")
  }
  top_k <- head(as.character(recommended_ids), k)
  if (length(top_k) == 0L) {
    return(0.0)
  }
  relevant_set <- unique(as.character(relevant_ids))
  mean(top_k %in% relevant_set)
}

#' Evaluate mean Precision@K across survey/evaluation rows with ratings
#' @param eval_df Data frame with columns: respondent_id, habit_id, rating,
#'   and predicted_relevance (or est_co2_kg_year fallback)
#' @param k Top-K cutoff (default: 5)
#' @param relevant_threshold Minimum rating treated as relevant (default: 4)
evaluate_precision_at_k <- function(eval_df, k = 5L, relevant_threshold = 4) {
  if (is.null(eval_df) || nrow(eval_df) == 0L) {
    return(list(k = as.integer(k), n_users = 0L, mean_precision = NA_real_, by_user = tibble()))
  }

  score_col <- if ("predicted_relevance" %in% names(eval_df)) {
    "predicted_relevance"
  } else if ("est_co2_kg_year" %in% names(eval_df)) {
    "est_co2_kg_year"
  } else {
    stop("eval_df must include 'predicted_relevance' or 'est_co2_kg_year'.")
  }

  by_user <- eval_df %>%
    group_by(respondent_id) %>%
    summarise(
      relevant_ids    = list(habit_id[rating >= relevant_threshold]),
      recommended_ids = list(habit_id[order(-.data[[score_col]])]),
      precision_at_k  = precision_at_k(recommended_ids[[1]], relevant_ids[[1]], k = k),
      .groups         = "drop"
    ) %>%
    select(respondent_id, precision_at_k)

  list(
    k              = as.integer(k),
    n_users        = nrow(by_user),
    mean_precision = round(mean(by_user$precision_at_k, na.rm = TRUE), 3),
    by_user        = by_user
  )
}