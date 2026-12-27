library(dplyr)
source("r_service/R/recommend_habits.R")

parse_num_prefix <- function(x) {
  x_chr <- trimws(as.character(x))
  x_chr[is.na(x_chr) | x_chr == "" | grepl("^Doesn't apply", x_chr, ignore.case = TRUE)] <- NA_character_
  suppressWarnings(as.numeric(sub("^([0-9]+(\\.[0-9]+)?).*$", "\\1", x_chr)))
}

prepare_survey_long <- function(survey_path = "r_service/data/Home Energy Habits Survey.csv",
                                catalogue_path = "r_service/data/habits_catalogue.csv") {
  raw <- read.csv(survey_path, stringsAsFactors = FALSE, check.names = FALSE)
  cat_df <- load_habits_catalogue(catalogue_path)

  ease_prefix <- "How easy would it be for you to do this most of the time? "
  habit_to_ease_col <- c(
    H01 = paste0(ease_prefix, "[Start the washing machine between 10:00 and 16:00]"),
    H02 = paste0(ease_prefix, "[Start the dishwasher between 10:00 and 16:00]"),
    H03 = paste0(ease_prefix, "[Charge my phone or laptop mostly between 10:00 and 16:00]"),
    H04 = paste0(ease_prefix, "[Turn my heating one step lower than usual]"),
    H05 = paste0(ease_prefix, "[Turn the heating down when I go to bed or leave home]"),
    H06 = paste0(ease_prefix, "[Open the window wide for a few minutes instead of leaving it tilted]"),
    H07 = paste0(ease_prefix, "[Shower for less than 5 minutes]"),
    H08 = paste0(ease_prefix, "[Switch devices completely off at night]")
  )

  wd_day <- parse_num_prefix(raw[["On a normal day, how many hours are you at home and awake? [Weekday, 10:00 to 16:00]"]])
  wd_eve <- parse_num_prefix(raw[["On a normal day, how many hours are you at home and awake? [Weekday, 16:00 to 22:00]"]])
  we_day <- parse_num_prefix(raw[["On a normal day, how many hours are you at home and awake? [Weekend, 10:00 to 16:00]"]])
  we_eve <- parse_num_prefix(raw[["On a normal day, how many hours are you at home and awake? [Weekend, 16:00 to 22:00]"]])

  day_hrs <- (5 * coalesce(wd_day, 0) + 2 * coalesce(we_day, 0)) / 7
  eve_hrs <- (5 * coalesce(wd_eve, 0) + 2 * coalesce(we_eve, 0)) / 7
  tot_hrs <- day_hrs + eve_hrs
  sched_fit <- ifelse(tot_hrs > 0, pmin(pmax(day_hrs / tot_hrs, 0), 1), 0.5)

  others <- coalesce(parse_num_prefix(raw[["How many people do you live with?"]]), 0)
  hh_size <- 1 + others

  rows_list <- lapply(seq_len(nrow(raw)), function(i) {
    resp_id <- sprintf("R%02d", i)
    do.call(rbind, lapply(names(habit_to_ease_col), function(hid) {
      col_name <- habit_to_ease_col[[hid]]
      if (!col_name %in% names(raw)) return(NULL)
      ease_1_7 <- parse_num_prefix(raw[[col_name]][i])
      if (is.na(ease_1_7)) return(NULL)

      rating_1_5 <- round(1 + (ease_1_7 - 1) * (4 / 6), 2)

      data.frame(
        respondent_id = resp_id,
        habit_id = hid,
        rating = rating_1_5,
        household_size = hh_size[i],
        schedule_fit = round(sched_fit[i], 3),
        stringsAsFactors = FALSE
      )
    }))
  })

  survey_long <- bind_rows(rows_list)
  filter(survey_long, habit_id %in% cat_df$habit_id)
}

long_survey <- prepare_survey_long()
fit <- train_relevance_glm(
  survey_df = long_survey,
  catalogue = load_habits_catalogue("r_service/data/habits_catalogue.csv"),
  model_out = "r_service/models/relevance_glm.rds"
)
print(summary(fit))