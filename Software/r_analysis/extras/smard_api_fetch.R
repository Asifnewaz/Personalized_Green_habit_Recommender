# =============================================================================
# Step 1 – Time series: get the data
# Download hourly German electricity generation by source from SMARD
# (Bundesnetzagentur, CC BY 4.0) and turn it into hourly CO2 intensity (g/kWh).
#
# How to run: open RStudio, set the working directory to this r_analysis folder
#   (Session > Set Working Directory > To Source File Location), then
#   source("01_fetch_smard.R")
# First run downloads ~1,500 small JSON files (a few minutes). Later runs only
# re-download the last two weeks, everything older comes from data/smard_cache.
#
# Output:
#   data/smard_generation_hourly.csv  – MWh per hour for every source (wide)
#   data/co2_intensity_hourly.csv     – the time series we will forecast
#   figures/01_last_14_days.png       – quick visual check
# =============================================================================

pkgs <- c("httr2", "jsonlite", "dplyr", "tibble", "tidyr", "purrr",
          "readr", "lubridate", "ggplot2")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, library, character.only = TRUE))

# ---- Settings ---------------------------------------------------------------
START_DATE <- "2023-01-01"          # ~2 years: enough for daily, weekly AND yearly patterns
REGION     <- "DE"
RES        <- "hour"
BASE_URL   <- "https://www.smard.de/app/chart_data"
CACHE_DIR  <- "data/smard_cache"
dir.create(CACHE_DIR, recursive = TRUE, showWarnings = FALSE)
dir.create("figures", showWarnings = FALSE)

# ---- Sources and emission factors -------------------------------------------
# Direct CO2 per kWh of electricity = fuel factor (UBA, t CO2/TJ) / plant efficiency.
#   lignite   ~113 t/TJ = 0.407 kg/kWh_th / 0.37  ≈ 1100 g/kWh_el
#   hard coal ~94  t/TJ = 0.340 kg/kWh_th / 0.42  ≈  810 g/kWh_el
#   gas       ~56  t/TJ = 0.201 kg/kWh_th / 0.50  ≈  400 g/kWh_el
#   other conventional (oil, waste, mine gas): rough 650 – team assumption
# Renewables and nuclear: 0 direct emissions (biomass counted as biogenic).
# Pumped storage is left out on purpose: its power was already counted when
# the water was pumped up, so adding it would double count.
# Change the numbers here if the team agrees on other factors – nothing else
# in the script needs to change.
sources <- tribble(
  ~filter, ~source,              ~g_per_kwh, ~renewable,
  1223,    "lignite",            1100,       FALSE,
  4069,    "hard_coal",           810,       FALSE,
  4071,    "gas",                 400,       FALSE,
  1227,    "other_conventional",  650,       FALSE,
  1224,    "nuclear",               0,       FALSE,
  4066,    "biomass",               0,       TRUE,
  1226,    "hydro",                 0,       TRUE,
  1225,    "wind_offshore",         0,       TRUE,
  4067,    "wind_onshore",          0,       TRUE,
  4068,    "solar",                 0,       TRUE,
  1228,    "other_renewables",      0,       TRUE
)

# ---- SMARD helpers ------------------------------------------------------------
get_json <- function(url) {
  request(url) |>
    req_user_agent("HIS student project Home Energy Coach (Frankfurt UAS)") |>
    req_retry(max_tries = 4) |>
    req_perform() |>
    resp_body_json(simplifyVector = TRUE)
}

start_ms <- as.numeric(as.POSIXct(START_DATE, tz = "Europe/Berlin")) * 1000
week_ms  <- 7 * 24 * 3600 * 1000

# SMARD stores each series in weekly files; the index lists their start times.
chunk_starts <- function(filter) {
  url <- sprintf("%s/%d/%s/index_%s.json", BASE_URL, filter, REGION, RES)
  ts <- get_json(url)$timestamps
  ts[ts >= start_ms - week_ms]
}

fetch_chunk <- function(filter, ts) {
  file <- file.path(CACHE_DIR, sprintf("%d_%s_%s_%.0f.rds", filter, REGION, RES, ts))
  recent <- ts > (as.numeric(Sys.time()) * 1000 - 2 * week_ms)   # may still be filling up
  if (file.exists(file) && !recent) return(readRDS(file))
  url <- sprintf("%s/%d/%s/%d_%s_%s_%.0f.json",
                 BASE_URL, filter, REGION, filter, REGION, RES, ts)
  s <- get_json(url)$series
  df <- if (length(s) == 0) tibble(ts_ms = numeric(), mwh = numeric())
        else tibble(ts_ms = s[, 1], mwh = s[, 2])        # JSON null -> NA
  saveRDS(df, file)
  Sys.sleep(0.15)                                         # be polite to the server
  df
}

# ---- Download -----------------------------------------------------------------
gen_long <- pmap_dfr(sources, function(filter, source, ...) {
  starts <- chunk_starts(filter)
  message(sprintf("%-20s %3d weekly files", source, length(starts)))
  map_dfr(starts, \(ts) fetch_chunk(filter, ts)) |> mutate(source = source)
})

gen <- gen_long |>
  filter(ts_ms >= start_ms) |>
  distinct(source, ts_ms, .keep_all = TRUE) |>
  mutate(time_utc = as_datetime(ts_ms / 1000, tz = "UTC")) |>
  select(time_utc, source, mwh) |>
  pivot_wider(names_from = source, values_from = mwh) |>
  arrange(time_utc)

# ---- CO2 intensity --------------------------------------------------------------
src   <- intersect(sources$source, names(gen))
m     <- as.matrix(gen[src]); m[is.na(m)] <- 0
fac   <- setNames(sources$g_per_kwh, sources$source)[src]
ren   <- sources$source[sources$renewable]
total <- rowSums(m)

# An hour only counts if the big sources have reported (the newest hours are often incomplete)
key_sources <- c("lignite", "hard_coal", "gas", "wind_onshore", "solar")
complete    <- complete.cases(gen[key_sources]) & total > 0

intensity <- tibble(
  time_utc        = gen$time_utc,
  time_local      = format(with_tz(gen$time_utc, "Europe/Berlin"), "%Y-%m-%dT%H:%M:%S%z"),
  date_local      = as.Date(with_tz(gen$time_utc, "Europe/Berlin")),
  hour_local      = hour(with_tz(gen$time_utc, "Europe/Berlin")),
  total_mwh       = total,
  renewable_share = ifelse(complete, rowSums(m[, intersect(ren, src), drop = FALSE]) / total, NA),
  g_per_kwh       = ifelse(complete, as.vector(m %*% fac) / total, NA)   # (MWh*g/kWh)/MWh = g/kWh
)

write_csv(gen,       "data/smard_generation_hourly.csv")
write_csv(intensity, "data/co2_intensity_hourly.csv")

# ---- Sanity checks (paste this console output back to Claude) ----------------------
ok <- filter(intensity, !is.na(g_per_kwh))
cat("\nHours downloaded:", nrow(intensity), " | complete hours:", nrow(ok),
    " | missing:", sum(is.na(intensity$g_per_kwh)), "\n")
cat("First hour:", format(min(ok$time_utc)), "UTC  | last complete hour:",
    format(max(ok$time_utc)), "UTC\n")
cat("Now:", format(Sys.time(), tz = "UTC", usetz = TRUE),
    "-> publication lag ≈", round(difftime(Sys.time(), max(ok$time_utc), units = "hours"), 1), "hours\n\n")
print(ok |>
  group_by(year = year(date_local)) |>
  summarise(hours = n(),
            mean_g_per_kwh = round(weighted.mean(g_per_kwh, total_mwh)),
            min = round(min(g_per_kwh)), max = round(max(g_per_kwh)),
            renewable_share = round(weighted.mean(renewable_share, total_mwh), 2)))
cat("\nCheck: yearly means should land roughly in the 300–400 g/kWh range",
    "(UBA/Agora report ~310–380 g/kWh for recent years, incl. upstream).\n")

p <- ok |>
  filter(time_utc >= max(time_utc) - days(14)) |>
  mutate(t = with_tz(time_utc, "Europe/Berlin")) |>
  ggplot(aes(t, g_per_kwh)) +
  geom_line(colour = "#40916C") +
  labs(title = "German grid CO2 intensity, last 14 days (SMARD)",
       x = NULL, y = "g CO2 / kWh") +
  theme_minimal()
ggsave("figures/01_last_14_days.png", p, width = 9, height = 4, dpi = 150)
print(p)
