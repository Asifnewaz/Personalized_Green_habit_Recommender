library(dplyr)
library(lubridate)

empty_habit_trends_df <- function() {
  tibble(
    user_id          = character(),
    habit_id         = character(),
    status           = character(),
    prompt_action    = character(),
    rolling_2wk_rate = numeric(),
    weeks_tracked    = integer()
  )
}

#' Evaluate opportunity-based habit adherence (Section V.B rules)
#' @param checkins_df Data frame with columns: user_id, habit_id, week_start (Date),
#'   due_opportunities (int), completed_opportunities (int)
evaluate_habit_adherence <- function(checkins_df) {
  if (is.null(checkins_df) || nrow(checkins_df) == 0) {
    return(empty_habit_trends_df())
  }

  checkins_df %>%
    mutate(
      due_opportunities       = as.numeric(due_opportunities),
      completed_opportunities = as.numeric(completed_opportunities),
      # Cap completed at due so duplicate check-ins cannot inflate adherence
      valid_completed = pmin(completed_opportunities, due_opportunities),
      weekly_rate     = ifelse(due_opportunities > 0, valid_completed / due_opportunities, NA_real_)
    ) %>%
    arrange(user_id, habit_id, week_start) %>%
    group_by(user_id, habit_id) %>%
    summarise(
      weeks_tracked      = as.integer(n()),
      rolling_2wk_rate   = round(mean(tail(weekly_rate, 2), na.rm = TRUE), 3),
      last_3_weeks_above = ifelse(
        n() >= 3,
        all(tail(weekly_rate, 3) >= 0.70, na.rm = TRUE),
        FALSE
      ),
      status = case_when(
        last_3_weeks_above ~ "stable",
        weeks_tracked >= 3 & rolling_2wk_rate < 0.70 ~ "at_risk",
        TRUE ~ "forming"
      ),
      prompt_action = case_when(
        status == "stable"  ~ "fade",
        status == "at_risk" ~ "resume",
        TRUE                ~ "keep"
      ),
      .groups = "drop"
    ) %>%
    select(
      user_id,
      habit_id,
      status,
      prompt_action,
      rolling_2wk_rate,
      weeks_tracked
    )
}