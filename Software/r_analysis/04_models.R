# =============================================================================
# Step 4 – Time series: statistical models
# Classic models that learn the daily (24 h) and weekly (168 h) cycles from the
# CO2 series itself. Same forecast setting and test period as the baselines:
# every day at 18:00, forecast tomorrow 00–23 using data published up to 16:00.
#
# Models (R package "forecast")
#   mstl_ets      MSTL decomposition, then ETS on the seasonally adjusted series;
#                 the seasonal cycles are repeated forward
#   mstl_arima    same, but ARIMA instead of ETS on the adjusted series
#   arima_fourier ARIMA with Fourier terms (sine/cosine pairs) for the 24 h and 168 h cycles
#   tbats         TBATS: built for several seasonal cycles at once (OFF by default)
#
# Note on TBATS: we tested it (refit every 4 weeks, re-applied to new data daily).
# The fitted smoothing parameter was outside the stable range (alpha > 1), and the
# forecasts exploded on 88 of 365 days (up to 340,000 g/kWh). A daily refit takes
# ~23 s per day (~2.5 h per backtest) and is too costly for the nightly job too.
# So TBATS is left out of the comparison. Set RUN_TBATS <- TRUE to reproduce this.
#
# Training window: the last 8 weeks before each forecast, so the models follow the
# season (the midday dip is deep in summer and shallow in winter).
# Refits: MSTL models every day (fast); ARIMA weekly and TBATS every 4 weeks (slow).
# Between refits, the fitted model is re-applied to the newest data without
# re-estimating its parameters.
#
# Runtime: about 12 minutes (mostly the weekly ARIMA refits; ~25 min with RUN_TBATS <- TRUE).
# Needs: data/processed/smard_hourly.csv, 00_helpers.R
# Output: results/04_model_metrics.csv, results/04_forecasts.csv, figures/04_*.png
# =============================================================================

pkgs <- c("readr", "dplyr", "tidyr", "lubridate", "ggplot2", "forecast")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, \(p) suppressPackageStartupMessages(library(p, character.only = TRUE))))
source("00_helpers.R")

dir.create("figures", showWarnings = FALSE)
dir.create("results", showWarnings = FALSE)
theme_set(theme_minimal(base_size = 11))

TRAIN_HOURS   <- 24 * 7 * 8     # 8 weeks
ARIMA_REFIT   <- 7              # days
TBATS_REFIT   <- 28             # days
RUN_TBATS     <- FALSE        # see note below
PERIODS       <- c(24, 168)

# ---- Data ------------------------------------------------------------------------------
d <- read_csv("data/processed/smard_hourly.csv", show_col_types = FALSE)
g <- build_grid(d); Y <- g$Y; Yi <- g$Yi; dates <- g$dates
y_all   <- flat_series(Y)
targets <- test_targets(Y)
cat("Test period:", format(dates[min(targets)]), "to", format(dates[max(targets)]),
    "|", length(targets), "days\n")

train_at <- function(i) {
  end <- cutoff_index(i)
  msts(y_all[(end - TRAIN_HOURS + 1):end], seasonal.periods = PERIODS)
}
tomorrow <- function(fc_mean) pmax(tail(as.numeric(fc_mean), 24), 0)   # last 24 steps = target day

# ---- Choose the number of Fourier terms (K) once, by AICc on the first window -------------
x0 <- train_at(targets[1])
grid_K <- expand.grid(k24 = c(4, 6, 8, 10), k168 = c(2, 4, 6))
grid_K$AICc <- apply(grid_K, 1, \(k) {
  fit <- tryCatch(auto.arima(x0, xreg = fourier(x0, K = k), seasonal = FALSE),
                  error = \(e) NULL)
  if (is.null(fit)) Inf else fit$aicc
})
K <- unlist(grid_K[which.min(grid_K$AICc), c("k24", "k168")])
cat("Fourier terms chosen by AICc: K =", K[1], "(24 h) and", K[2], "(168 h)\n")

# ---- Backtest --------------------------------------------------------------------------
rows <- list()
add <- function(method, i, f) {
  rows[[length(rows) + 1]] <<- tibble(method = method, date = dates[i], hour = 0:23,
                                      actual = Y[i, ], forecast = f)
}
arima_fit <- NULL; tbats_fit <- NULL
t_start <- Sys.time()

for (n in seq_along(targets)) {
  i <- targets[n]; x <- train_at(i)

  # Baselines again, so the comparison table is complete
  add("baseline_latest", i, c(Yi[i - 1, 1:(KNOWN_UNTIL + 1)], Yi[i - 2, (KNOWN_UNTIL + 2):24]))
  add("baseline_mean28", i, c(colMeans(Yi[(i - 28):(i - 1), 1:(KNOWN_UNTIL + 1)]),
                              colMeans(Yi[(i - 29):(i - 2), (KNOWN_UNTIL + 2):24])))

  dec <- mstl(x)
  add("mstl_ets",   i, tomorrow(forecast(dec, method = "ets",   h = H_AHEAD)$mean))
  add("mstl_arima", i, tomorrow(forecast(dec, method = "arima", h = H_AHEAD)$mean))

  X  <- fourier(x, K = K)
  Xf <- fourier(x, K = K, h = H_AHEAD)
  if (is.null(arima_fit) || (n - 1) %% ARIMA_REFIT == 0) {
    arima_fit <- auto.arima(x, xreg = X, seasonal = FALSE)
  }
  upd <- Arima(x, model = arima_fit, xreg = X)          # same parameters, newest data
  add("arima_fourier", i, tomorrow(forecast(upd, xreg = Xf)$mean))

  if (RUN_TBATS) {
    if (is.null(tbats_fit) || (n - 1) %% TBATS_REFIT == 0) {
      tbats_fit <- tbats(x, use.parallel = FALSE)
    }
    add("tbats", i, tomorrow(forecast(tbats(x, model = tbats_fit), h = H_AHEAD)$mean))
  }

  if (n %% 30 == 0) cat(sprintf("  %3d / %d days  (%.1f min)\n", n, length(targets),
                                as.numeric(difftime(Sys.time(), t_start, units = "mins"))))
}
fc <- bind_rows(rows)

# ---- Results ------------------------------------------------------------------------------
s <- score(fc)
cat("\nResults over", length(targets), "test days",
    "(MAE/RMSE in g CO2/kWh; window and saving in %):\n")
print(as.data.frame(s$metrics), row.names = FALSE)
cat("\nMAE by season (g/kWh):\n"); print(as.data.frame(s$by_season), row.names = FALSE)

best_model <- s$metrics |> filter(!grepl("^baseline", method)) |> slice(1)
best_base  <- s$metrics |> filter(grepl("^baseline", method)) |> slice_min(MAE, n = 1)
cat(sprintf("\nBest model: %s, MAE %.1f vs best baseline %.1f (%+.0f%%)\n",
            best_model$method, best_model$MAE, best_base$MAE,
            100 * (best_model$MAE - best_base$MAE) / best_base$MAE))

write_csv(s$metrics, "results/04_model_metrics.csv")
write_csv(fc,        "results/04_forecasts.csv")

# ---- Figures ----------------------------------------------------------------------------------
cols <- c(baseline_latest = "#93A89D", baseline_mean28 = "#C9D6CF", mstl_ets = "#40916C",
          mstl_arima = "#1B4332", arima_fourier = "#E76F51", tbats = "#FFCB42")

p1 <- s$metrics |>
  mutate(method = reorder(method, -MAE)) |>
  ggplot(aes(MAE, method, fill = method)) +
  geom_col(show.legend = FALSE) +
  geom_text(aes(label = MAE), hjust = -0.15, size = 3.5) +
  scale_fill_manual(values = cols) +
  scale_x_continuous(expand = expansion(mult = c(0, 0.12))) +
  labs(title = "Next-day forecast error: statistical models vs baselines",
       subtitle = paste0("Mean absolute error over ", length(targets),
                         " test days, forecast made at 18:00 the day before"),
       x = "MAE (g CO2 / kWh)", y = NULL)
ggsave("figures/04_1_mae_comparison.png", p1, width = 9, height = 4, dpi = 150, bg = "white")

p2 <- fc |>
  mutate(season = season_of(date)) |>
  group_by(method, season) |>
  summarise(MAE = mean(abs(forecast - actual)), .groups = "drop") |>
  ggplot(aes(season, MAE, fill = method)) +
  geom_col(position = position_dodge(width = 0.8), width = 0.75) +
  scale_fill_manual(values = cols) +
  labs(title = "Error by season", x = NULL, y = "MAE (g CO2 / kWh)", fill = NULL)
ggsave("figures/04_2_mae_by_season.png", p2, width = 9, height = 4, dpi = 150, bg = "white")

ex_from <- max(fc$date) - 13
p3 <- fc |>
  filter(date >= ex_from, method %in% c(best_model$method, "baseline_latest")) |>
  mutate(t = as.POSIXct(date) + hours(hour)) |>
  ggplot(aes(t)) +
  geom_line(aes(y = actual), colour = "grey30", linewidth = 0.6) +
  geom_line(aes(y = forecast, colour = method), linewidth = 0.6) +
  scale_colour_manual(values = cols) +
  labs(title = paste0("Last 14 test days: actual (grey), best model (", best_model$method,
                      ") and best baseline"),
       subtitle = "The models learn the daily shape well but still cannot see a change in the weather coming",
       x = NULL, y = "g CO2 / kWh", colour = NULL)
ggsave("figures/04_3_example_forecasts.png", p3, width = 9, height = 4, dpi = 150, bg = "white")
