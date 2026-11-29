# ==============================================================================
# Module: r_service/R/grid_status.R
# Description: Single source of truth for the absolute grid-intensity bands
#              (green / moderate / high). Used by the SMARD ingest step and by
#              the forecast step so both label the same value the same way.
# ==============================================================================

# Upper bounds in g CO2/kWh: green < 250, moderate 250-400, high > 400
GRID_STATUS_GREEN_MAX_G    <- 250
GRID_STATUS_MODERATE_MAX_G <- 400

#' Classify grid carbon intensity into absolute bands
#' @param co2_g_per_kwh Numeric vector of intensities (g CO2/kWh)
#' @return Character vector: "green", "moderate", "high" (NA stays NA)
classify_grid_status <- function(co2_g_per_kwh) {
  dplyr::case_when(
    is.na(co2_g_per_kwh)                        ~ NA_character_,
    co2_g_per_kwh <  GRID_STATUS_GREEN_MAX_G    ~ "green",
    co2_g_per_kwh <= GRID_STATUS_MODERATE_MAX_G ~ "moderate",
    TRUE                                        ~ "high"
  )
}
