# =============================================================================
# Step 1 – Time series: prepare the data
# Reads the SMARD CSV downloads in data/ (Bundesnetzagentur | SMARD.de, CC BY 4.0),
# combines all years into one hourly table and computes the grid's CO2 intensity.
#
# Expected files in data/ (one per category and year, names as SMARD gives them):
#   Realisierte_Erzeugung_<from>_<to>_Stunde.csv              actual generation by source
#   Prognostizierte_Erzeugung_Day-Ahead_<from>_<to>_Stunde.csv day-ahead wind/PV forecast
#   Realisierter_Stromverbrauch_<from>_<to>_Stunde.csv        actual load
#   Prognostizierter_Stromverbrauch_<from>_<to>_Stunde.csv    day-ahead load forecast
# To update: download the current year again from smard.de and overwrite the 2026 files.
#
# How to run (RStudio): Session > Set Working Directory > To Source File Location,
#   then source("01_prepare_data.R")
# Output: data/processed/smard_hourly.csv, figures/01_last_14_days.png
# =============================================================================

pkgs <- c("readr", "dplyr", "purrr", "stringr", "lubridate", "ggplot2")
missing <- pkgs[!pkgs %in% rownames(installed.packages())]
if (length(missing)) install.packages(missing)
invisible(lapply(pkgs, library, character.only = TRUE))

DATA_DIR <- "data"
dir.create(file.path(DATA_DIR, "processed"), showWarnings = FALSE)
dir.create("figures", showWarnings = FALSE)
loc <- locale(decimal_mark = ",", grouping_mark = ".", encoding = "UTF-8")

# ---- Emission factors (direct CO2 per kWh of electricity) -------------------
# Fuel factor from UBA (t CO2/TJ) divided by a typical plant efficiency:
#   lignite   ~113 t/TJ = 0.407 kg/kWh_th / 0.37 ≈ 1100 g/kWh_el
#   hard coal  ~94 t/TJ = 0.340 kg/kWh_th / 0.42 ≈  810 g/kWh_el
#   gas        ~56 t/TJ = 0.201 kg/kWh_th / 0.50 ≈  400 g/kWh_el
#   other conventional (oil, waste, mine gas): 650, team assumption
# Renewables and nuclear: 0 direct emissions. Pumped storage is left out of the
# total: that power was already counted when the water was pumped up.
EF <- c(lignite = 1100, hard_coal = 810, gas = 400, other_conventional = 650)

# ---- German SMARD column names -> English names --------------------------------
map_gen <- c("Biomasse" = "biomass", "Wasserkraft" = "hydro",
             "Wind Offshore" = "wind_offshore", "Wind Onshore" = "wind_onshore",
             "Photovoltaik" = "solar", "Sonstige Erneuerbare" = "other_renewables",
             "Kernenergie" = "nuclear", "Braunkohle" = "lignite",
             "Steinkohle" = "hard_coal", "Erdgas" = "gas",
             "Pumpspeicher" = "pumped_storage",
             "Sonstige Konventionelle" = "other_conventional")
map_fc_gen <- c("Gesamt" = "fc_gen_total", "Photovoltaik und Wind" = "fc_wind_solar",
                "Wind Offshore" = "fc_wind_offshore", "Wind Onshore" = "fc_wind_onshore",
                "Photovoltaik" = "fc_solar", "Sonstige" = "fc_other")
map_load <- c("Netzlast" = "load", "Netzlast inkl. Pumpspeicher" = "load_incl_pumped",
              "Pumpspeicher" = "pumped_storage_load", "Residuallast" = "residual_load")
map_fc_load <- c("Netzlast" = "fc_load", "Residuallast" = "fc_residual_load")

# ---- Reader ----------------------------------------------------------------------
# SMARD files use local time (Europe/Berlin). On daylight-saving days a day has
# 23 or 25 rows, and the autumn hour 02:00 appears twice. Each yearly file has
# no gaps, so the safest UTC time is: first row in UTC + 1 hour per row.
read_smard_file <- function(path, map) {
  raw <- read_delim(path, delim = ";", locale = loc, trim_ws = TRUE,
                    col_types = cols(.default = col_character()))
  names(raw) <- str_remove(names(raw), "\\s*\\[.*$")
  if (!all(names(map) %in% names(raw)))
    stop("Unexpected columns in ", basename(path), ": ", paste(names(raw), collapse = ", "))

  t0  <- with_tz(dmy_hm(raw[["Datum von"]][1], tz = "Europe/Berlin"), "UTC")
  out <- raw |>
    select(all_of(names(map))) |>
    rename(all_of(setNames(names(map), map))) |>
    mutate(across(everything(), \(x) parse_number(x, na = c("-", ""), locale = loc)))
  out$time_utc <- t0 + hours(seq_len(nrow(out)) - 1)

  # Check that our UTC times give back SMARD's own local labels
  back <- format(with_tz(out$time_utc, "Europe/Berlin"), "%d.%m.%Y %H:%M")
  if (any(back != raw[["Datum von"]]))
    stop("Time conversion mismatch in ", basename(path))
  out
}

load_category <- function(prefix, map) {
  files <- list.files(DATA_DIR, full.names = TRUE,
                      pattern = paste0("^", prefix, "_\\d{12}_\\d{12}_Stunde\\.csv$"))
  if (!length(files)) stop("No files found for ", prefix)
  message(sprintf("%-38s %d file(s)", prefix, length(files)))
  map_dfr(files, read_smard_file, map = map) |>
    distinct(time_utc, .keep_all = TRUE) |>
    arrange(time_utc)
}

gen     <- load_category("Realisierte_Erzeugung", map_gen)
fc_gen  <- load_category("Prognostizierte_Erzeugung_Day-Ahead", map_fc_gen)
load    <- load_category("Realisierter_Stromverbrauch", map_load)
fc_load <- load_category("Prognostizierter_Stromverbrauch", map_fc_load)

# ---- Combine and compute CO2 intensity ---------------------------------------------
last_fc <- max(fc_gen$time_utc[!is.na(fc_gen$fc_wind_onshore)])   # usually end of tomorrow

smard <- gen |>
  full_join(fc_gen,  by = "time_utc") |>
  full_join(load,    by = "time_utc") |>
  full_join(fc_load, by = "time_utc") |>
  filter(time_utc <= last_fc) |>
  arrange(time_utc) |>
  mutate(
    nuclear         = if_else(is.na(nuclear) & !is.na(lignite), 0, nuclear),  # plants shut 15 Apr 2023
    renewables      = biomass + hydro + wind_offshore + wind_onshore + solar + other_renewables,
    gen_total       = renewables + nuclear + lignite + hard_coal + gas + other_conventional,
    renewable_share = renewables / gen_total,
    g_per_kwh       = (lignite * EF[["lignite"]] + hard_coal * EF[["hard_coal"]] +
                       gas * EF[["gas"]] + other_conventional * EF[["other_conventional"]]) / gen_total,
    t_local    = with_tz(time_utc, "Europe/Berlin"),
    time_local = format(t_local, "%Y-%m-%dT%H:%M:%S%z"),
    date_local = as.Date(t_local, tz = "Europe/Berlin"),
    hour_local = hour(t_local)
  ) |>
  select(time_utc, time_local, date_local, hour_local, g_per_kwh, renewable_share,
         gen_total, everything(), -t_local)

write_csv(smard, file.path(DATA_DIR, "processed", "smard_hourly.csv"))

# ---- Sanity checks ---------------------------------------------------------------------
ok <- filter(smard, !is.na(g_per_kwh))
last_actual <- max(ok$time_utc)
holes <- sum(is.na(smard$g_per_kwh[smard$time_utc <= last_actual]))
cat("\nRows:", nrow(smard), "| hours with CO2 intensity:", nrow(ok),
    "| gaps in history:", holes, "\n")
cat("Actual data until:", format(with_tz(last_actual, "Europe/Berlin"), usetz = TRUE),
    "| day-ahead forecasts until:", format(with_tz(last_fc, "Europe/Berlin"), usetz = TRUE), "\n\n")
print(ok |>
  group_by(year = year(date_local)) |>
  summarise(hours = n(),
            mean_g_per_kwh  = round(weighted.mean(g_per_kwh, gen_total)),
            min = round(min(g_per_kwh)), max = round(max(g_per_kwh)),
            renewable_share = round(weighted.mean(renewable_share, gen_total), 3)))

p <- ok |>
  filter(time_utc >= last_actual - days(14)) |>
  ggplot(aes(with_tz(time_utc, "Europe/Berlin"), g_per_kwh)) +
  geom_line(colour = "#40916C") +
  labs(title = "German grid CO2 intensity, last 14 days",
       subtitle = "Computed from SMARD actual generation by source",
       x = NULL, y = "g CO2 / kWh") +
  theme_minimal()
ggsave("figures/01_last_14_days.png", p, width = 9, height = 4, dpi = 150)
print(p)
