# =============================================================================
# Step 2 – Time series: explore the data
# Answers the questions the model choice depends on:
#   1. Is there a trend?                      -> long-term plot, yearly means
#   2. Which seasonal cycles are there?       -> daily, weekly, yearly profiles, ACF
#   3. How strong is each cycle?              -> MSTL decomposition (24 h + 168 h)
#   4. What drives the CO2 intensity?         -> renewables, residual load (for step 5)
#   5. Is the green window worth it?          -> daily spread, best 3-hour window
#   6. How hard is "tomorrow"?                -> lag correlations (preview of step 3)
#
# Needs: data/processed/smard_hourly.csv from 01_prepare_data.R
# Output: figures/02_*.png and printed key numbers for the report
# =============================================================================

pkgs <- c("readr", "dplyr", "tidyr", "lubridate", "ggplot2", "patchwork", "forecast")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, library, character.only = TRUE))

dir.create("figures", showWarnings = FALSE)
theme_set(theme_minimal(base_size = 11))
GREEN <- "#40916C"; ORANGE <- "#E76F51"; INK <- "#1B4332"
save_fig <- function(p, name, w = 9, h = 4.5) {
  ggsave(file.path("figures", name), p, width = w, height = h, dpi = 150, bg = "white")
}

# ---- Load ------------------------------------------------------------------------
d <- read_csv("data/processed/smard_hourly.csv", show_col_types = FALSE) |>
  filter(!is.na(g_per_kwh)) |>
  mutate(
    t       = with_tz(time_utc, "Europe/Berlin"),
    year    = year(t),
    month   = month(t, label = TRUE, abbr = TRUE),
    wday    = wday(t, label = TRUE, week_start = 1),
    weekend = if_else(wday %in% c("Sat", "Sun"), "Weekend", "Weekday"),
    season  = case_when(month(t) %in% c(12, 1, 2) ~ "Winter",
                        month(t) %in% 3:5         ~ "Spring",
                        month(t) %in% 6:8         ~ "Summer",
                        TRUE                      ~ "Autumn"),
    season  = factor(season, levels = c("Winter", "Spring", "Summer", "Autumn"))
  )
cat("Hours:", nrow(d), "from", format(min(d$t)), "to", format(max(d$t)), "\n")
cat("Overall: mean", round(mean(d$g_per_kwh)), "| sd", round(sd(d$g_per_kwh)),
    "| min", round(min(d$g_per_kwh)), "| max", round(max(d$g_per_kwh)), "g/kWh\n\n")

# ---- 1. Long-term view: trend + yearly seasonality ----------------------------------
daily <- d |>
  group_by(date_local) |>
  summarise(mean = mean(g_per_kwh), lo = min(g_per_kwh), hi = max(g_per_kwh), .groups = "drop")

p1 <- ggplot(daily, aes(date_local)) +
  geom_ribbon(aes(ymin = lo, ymax = hi), fill = GREEN, alpha = 0.18) +
  geom_line(aes(y = mean), colour = GREEN, linewidth = 0.3) +
  geom_smooth(aes(y = mean), method = "loess", span = 0.15, se = FALSE,
              colour = INK, linewidth = 0.8, formula = y ~ x) +
  labs(title = "Daily CO2 intensity of the German grid, 2023-2026",
       subtitle = "Line: daily mean | band: lowest to highest hour of the day | dark line: smoothed trend",
       x = NULL, y = "g CO2 / kWh")
save_fig(p1, "02_1_long_term.png")

p1b <- ggplot(d, aes(month, g_per_kwh)) +
  geom_boxplot(fill = GREEN, alpha = 0.35, outlier.size = 0.2, outlier.alpha = 0.3) +
  labs(title = "Yearly cycle: CO2 intensity by month (all hours, 2023-2026)",
       subtitle = "Winter: little sun, high demand -> dirtier grid",
       x = NULL, y = "g CO2 / kWh")
save_fig(p1b, "02_2_by_month.png", h = 4)

# ---- 2. Daily and weekly cycle ---------------------------------------------------------
prof <- d |>
  group_by(season, hour_local) |>
  summarise(mean = mean(g_per_kwh), q25 = quantile(g_per_kwh, .25),
            q75 = quantile(g_per_kwh, .75), .groups = "drop")

p2 <- ggplot(prof, aes(hour_local, mean)) +
  geom_ribbon(aes(ymin = q25, ymax = q75), fill = GREEN, alpha = 0.2) +
  geom_line(colour = GREEN, linewidth = 1) +
  facet_wrap(~season, nrow = 1) +
  scale_x_continuous(breaks = c(0, 6, 12, 18, 23)) +
  labs(title = "Daily cycle by season",
       subtitle = "Mean and middle 50% of hours. The midday solar dip is deep in summer and almost gone in winter.",
       x = "Hour of day (local time)", y = "g CO2 / kWh")
save_fig(p2, "02_3_daily_profile_by_season.png", h = 3.8)

heat <- d |>
  group_by(wday, hour_local) |>
  summarise(mean = mean(g_per_kwh), .groups = "drop")

p3 <- ggplot(heat, aes(hour_local, wday, fill = mean)) +
  geom_tile() +
  scale_fill_gradient(low = "#D8F3DC", high = ORANGE, name = "g/kWh") +
  scale_x_continuous(breaks = seq(0, 23, 3), expand = c(0, 0)) +
  scale_y_discrete(limits = rev) +
  labs(title = "Weekly cycle: mean CO2 intensity by weekday and hour",
       subtitle = "Weekends are cleaner: lower demand, same renewables",
       x = "Hour of day (local time)", y = NULL)
save_fig(p3, "02_4_weekday_hour_heatmap.png", h = 3.8)

wk <- d |> group_by(weekend) |> summarise(mean = mean(g_per_kwh))
cat("Weekday mean:", round(wk$mean[wk$weekend == "Weekday"]),
    "| weekend mean:", round(wk$mean[wk$weekend == "Weekend"]), "g/kWh\n")
pk <- prof |> group_by(season) |>
  summarise(cleanest_hour = hour_local[which.min(mean)], cleanest = round(min(mean)),
            dirtiest_hour = hour_local[which.max(mean)], dirtiest = round(max(mean)))
cat("\nAverage daily profile per season:\n"); print(pk)

# ---- 3. Autocorrelation ---------------------------------------------------------------
y_all <- d$g_per_kwh
ac <- acf(y_all, lag.max = 24 * 15, plot = FALSE)
ac_df <- tibble(lag = as.numeric(ac$lag), acf = as.numeric(ac$acf))[-1, ]
ci <- 1.96 / sqrt(length(y_all))

p4 <- ggplot(ac_df, aes(lag, acf)) +
  geom_hline(yintercept = c(-ci, ci), linetype = "dashed", colour = "grey50") +
  geom_segment(aes(xend = lag, yend = 0), colour = GREEN, linewidth = 0.3) +
  geom_vline(xintercept = c(24, 168, 336), colour = ORANGE, alpha = 0.5) +
  scale_x_continuous(breaks = c(0, 24, 48, 72, 168, 336)) +
  labs(title = "Autocorrelation of hourly CO2 intensity (lags up to 15 days)",
       subtitle = "Slow decay = strong persistence (weather lasts days); bumps at 24 h and 168 h = daily and weekly cycle",
       x = "Lag (hours)", y = "ACF")
save_fig(p4, "02_5_acf.png", h = 3.8)

lag_cor <- function(k) cor(y_all[-(1:k)], y_all[1:(length(y_all) - k)])
cat("\nCorrelation with the same hour ... 1 h ago:", round(lag_cor(1), 2),
    "| 24 h ago:", round(lag_cor(24), 2), "| 48 h ago:", round(lag_cor(48), 2),
    "| 168 h ago:", round(lag_cor(168), 2), "\n")

# ---- 4. MSTL decomposition (daily + weekly seasonality) ---------------------------------
# Last 12 weeks, so the daily pattern is visible in the plot
last <- tail(d, 24 * 7 * 12)
y_msts <- msts(last$g_per_kwh, seasonal.periods = c(24, 168))
dec <- mstl(y_msts)
dec_df <- as_tibble(as.data.frame(unclass(dec))) |>
  mutate(t = last$t) |>
  rename(any_of(c(daily = "Seasonal24", weekly = "Seasonal168"))) |>
  pivot_longer(-t, names_to = "component") |>
  mutate(component = factor(component,
                            levels = c("Data", "Trend", "daily", "weekly", "Remainder"),
                            labels = c("Data", "Trend", "Daily cycle (24 h)",
                                       "Weekly cycle (168 h)", "Remainder")))

p5 <- ggplot(dec_df, aes(t, value)) +
  geom_line(colour = GREEN, linewidth = 0.35) +
  facet_wrap(~component, ncol = 1, scales = "free_y", strip.position = "left") +
  labs(title = "MSTL decomposition, last 12 weeks",
       subtitle = "CO2 intensity = trend + daily cycle + weekly cycle + remainder",
       x = NULL, y = NULL) +
  theme(strip.placement = "outside", strip.text = element_text(hjust = 0))
save_fig(p5, "02_6_mstl_decomposition.png", h = 7.5)

# Strength of each component (Wang, Smith & Hyndman 2006): 1 - Var(R) / Var(S + R)
dec_full <- mstl(msts(tail(y_all, 24 * 365), seasonal.periods = c(24, 168)))
R <- dec_full[, "Remainder"]
strength <- function(comp) max(0, 1 - var(R) / var(comp + R))
cat("\nStrength over the last 365 days (0 = none, 1 = dominant):",
    "trend", round(strength(dec_full[, "Trend"]), 2),
    "| daily", round(strength(dec_full[, "Seasonal24"]), 2),
    "| weekly", round(strength(dec_full[, "Seasonal168"]), 2), "\n")

# ---- 5. Drivers (inputs for the regression model in step 5) -----------------------------
set.seed(1)
samp <- slice_sample(d, n = 6000)
p6a <- ggplot(samp, aes(renewable_share * 100, g_per_kwh)) +
  geom_point(alpha = 0.15, size = 0.5, colour = GREEN) +
  labs(x = "Renewable share (%)", y = "g CO2 / kWh", title = "vs. renewable share")
p6b <- ggplot(samp, aes(fc_residual_load / 1000, g_per_kwh)) +
  geom_point(alpha = 0.15, size = 0.5, colour = GREEN) +
  labs(x = "Day-ahead FORECAST residual load (GWh)", y = NULL,
       title = "vs. forecast residual load")
p6 <- (p6a | p6b) +
  plot_annotation(title = "What drives CO2 intensity",
                  subtitle = "Right: residual load = load minus wind and solar, known from SMARD's forecast the day before")
save_fig(p6, "02_7_drivers.png", h = 4)

drivers <- c(renewable_share = "renewable share (actual)",
             residual_load = "residual load (actual)",
             fc_residual_load = "residual load (day-ahead forecast)",
             fc_wind_solar = "wind + solar (day-ahead forecast)",
             fc_load = "load (day-ahead forecast)")
cat("\nCorrelation of CO2 intensity with:\n")
for (v in names(drivers)) {
  r <- cor(d$g_per_kwh, d[[v]], use = "complete.obs")
  cat(sprintf("  %-38s r = %5.2f  (R² = %.2f)\n", drivers[[v]], r, r^2))
}

# ---- 6. Is the green window worth it? --------------------------------------------------
# Best 3-hour window per day (e.g. a washing machine run), vs. the daily mean
win <- d |>
  arrange(time_utc) |>
  group_by(date_local) |>
  filter(n() >= 23) |>
  mutate(w3 = (g_per_kwh + lead(g_per_kwh) + lead(g_per_kwh, 2)) / 3) |>
  summarise(season     = first(season),
            day_mean   = mean(g_per_kwh),
            spread     = max(g_per_kwh) - min(g_per_kwh),
            best_w3    = min(w3, na.rm = TRUE),
            best_start = hour_local[which.min(w3)],
            .groups = "drop") |>
  mutate(saving_pct = 100 * (day_mean - best_w3) / day_mean)

p7a <- ggplot(win, aes(best_start)) +
  geom_bar(fill = GREEN) +
  facet_wrap(~season, nrow = 1) +
  scale_x_continuous(breaks = c(0, 6, 12, 18)) +
  labs(title = "When does the greenest 3-hour window start?",
       subtitle = "One count per day, 2023-2026. Summer: almost always midday. Winter: spread over the whole day.",
       x = "Start hour (local time)", y = "Days")
p7b <- ggplot(win, aes(season, saving_pct)) +
  geom_boxplot(fill = GREEN, alpha = 0.35, outlier.size = 0.4) +
  labs(title = "CO2 saved by using the greenest 3-hour window instead of a random time",
       x = NULL, y = "% below the daily mean")
p7 <- p7a / p7b
save_fig(p7, "02_8_green_window.png", h = 7)

cat("\nGreen window (best 3 h of the day vs daily mean):\n")
print(win |>
  group_by(season) |>
  summarise(median_spread_g  = round(median(spread)),
            median_saving_pct = round(median(saving_pct)),
            share_midday_start = paste0(round(100 * mean(best_start %in% 10:14)), "%"),
            .groups = "drop"))
cat("All days: median saving", round(median(win$saving_pct)), "%\n")
