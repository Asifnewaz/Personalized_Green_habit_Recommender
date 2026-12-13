"""Client for the internal R analytics service (r_service/plumber.R).

All data analysis stays in R. This module only moves data in and out of the
R endpoints and translates field names and habit codes between the public API
contract and the R service:

    R endpoint              used by
    GET  /health            GET /ready
    POST /recommendations   PUT /me/profile (the only synchronous call) and the nightly job
    GET  /green-hours       grid refresh job -> cached for GET /grid/intensity
    POST /habit-trends      nightly job -> cached adherence for habit detail / impact
    POST /jobs/nightly      nightly job (SMARD ingest, forecast, back-test)
"""

from __future__ import annotations

from collections import defaultdict
from datetime import datetime, timezone
from typing import Any, Protocol

import httpx

from . import catalogue
from .config import BERLIN


class RServiceError(Exception):
    """R is unreachable, too slow or returned an error."""


class RAnalytics(Protocol):
    def health(self) -> dict: ...
    def recommendations(self, profile: dict) -> dict: ...
    def green_hours(self) -> dict: ...
    def habit_trends(self, checkins: list[dict]) -> list[dict]: ...
    def run_nightly(self) -> dict: ...


class HttpRAnalytics:
    def __init__(self, base_url: str, timeout_s: float = 1.5, batch_timeout_s: float = 900.0) -> None:
        self._base = base_url.rstrip("/")
        self._timeout = timeout_s
        self._batch_timeout = batch_timeout_s

    def _call(self, method: str, path: str, *, json: Any = None, timeout: float | None = None) -> Any:
        try:
            resp = httpx.request(method, self._base + path, json=json, timeout=timeout or self._timeout)
        except httpx.HTTPError as exc:
            raise RServiceError(f"{method} {path}: {exc}") from exc
        if resp.status_code >= 400:
            raise RServiceError(f"{method} {path}: HTTP {resp.status_code}")
        try:
            return resp.json()
        except ValueError as exc:
            raise RServiceError(f"{method} {path}: invalid JSON") from exc

    def health(self) -> dict:
        return self._call("GET", "/health")

    def recommendations(self, profile: dict) -> dict:
        return self._call("POST", "/recommendations", json=profile)

    def green_hours(self) -> dict:
        return self._call("GET", "/green-hours", timeout=10.0)

    def habit_trends(self, checkins: list[dict]) -> list[dict]:
        body = self._call("POST", "/habit-trends", json={"checkins": checkins}, timeout=30.0)
        return body.get("trends") or []

    def run_nightly(self) -> dict:
        return self._call("POST", "/jobs/nightly", timeout=self._batch_timeout)


# ---------------------------------------------------------------------------
# Translation between the public API and the R service
# ---------------------------------------------------------------------------

_HEATING = {"gas_central": "gas", "district": "district", "electric_heaters": "electric", "heat_pump": "electric"}
_HOT_WATER = {
    "central_boiler": "central",
    "electric_instant": "electric_boiler",
    "electric_tank": "electric_boiler",
    "not_sure": "central",
}


def _r_ids(codes) -> list[str]:
    ids = []
    for code in codes:
        habit = catalogue.get(code)
        if habit and habit["r_habit_id"]:
            ids.append(habit["r_habit_id"])
    return ids


def to_r_profile(profile: dict, user_habits: dict[str, dict], completed_one_time: list[str]) -> dict:
    """Map PUT /me/profile answers to the profile list read by recommend_habits() in R."""
    appliances = profile.get("appliances") or []
    active = [c for c, h in user_habits.items() if h["status"] in ("active", "automatic")]
    dismissed = [c for c, h in user_habits.items() if h["status"] == "dismissed"]
    return {
        "household_size": profile["household_size"],
        "has_washing_machine": "washer" in appliances,
        "has_dishwasher": "dishwasher" in appliances,
        # The questionnaire has no thermostat question yet; every listed heating type has controls.
        "has_heating_control": True,
        "heating_type": _HEATING.get(profile.get("heating"), "gas"),
        "hot_water_type": _HOT_WATER.get(profile.get("hot_water"), "central"),
        "completed_habits": _r_ids(active + completed_one_time),
        "dismissed_habits": _r_ids(dismissed),
    }


def _rows(value: Any) -> list[dict]:
    """plumber serialises a data frame as a list of row objects (or columns as lists)."""
    if isinstance(value, list):
        return [r for r in value if isinstance(r, dict)]
    if isinstance(value, dict) and value and all(isinstance(v, list) for v in value.values()):
        n = len(next(iter(value.values())))
        return [{k: v[i] for k, v in value.items()} for i in range(n)]
    return []


def from_r_recommendations(body: dict) -> dict:
    """Translate R recommendations to API habit codes. R habits without an API code are skipped."""
    items = []
    for row in _rows(body.get("recommendations")):
        habit = catalogue.by_r_id(str(row.get("habit_id")))
        if habit is None:
            continue
        items.append({
            "code": habit["code"],
            "relevance": row.get("predicted_relevance"),
            "co2_kg_per_year": row.get("est_co2_kg_year"),
            "why_this": row.get("why_this"),
        })
    return {
        "model_source": body.get("model_source"),
        "forecast_source": body.get("forecast_source"),
        "items": items,
    }


def _parse_time(value: str) -> datetime:
    text = str(value).strip().replace(" ", "T")
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    dt = datetime.fromisoformat(text)
    if dt.tzinfo is None:  # readr writes and reads POSIXct as UTC
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(BERLIN)


def parse_green_hours(body: dict) -> list[dict]:
    """Turn the R /green-hours snapshot into one cached record per local (Berlin) date."""
    days: dict[str, dict] = {}
    windows: dict[str, dict[Any, list]] = defaultdict(lambda: defaultdict(list))
    generated_at = _parse_time(body["issue_time"]).isoformat() if body.get("issue_time") else None
    for row in _rows(body.get("hours")):
        if row.get("datetime") is None or row.get("forecast_co2_g") is None:
            continue
        local = _parse_time(row["datetime"])
        date = local.date().isoformat()
        day = days.setdefault(date, {
            "date": date, "kind": "forecast", "source": "SMARD", "generated_at": generated_at,
            "is_stale": bool(body.get("is_stale")), "grams_per_kwh": [None] * 24, "windows": [],
        })
        grams = float(row["forecast_co2_g"])
        day["grams_per_kwh"][local.hour] = round(grams)
        window_id = row.get("green_window_id")
        if window_id not in (None, "NA"):
            windows[date][window_id].append((local.hour, grams, row.get("window_grid_status")))
    for date, by_id in windows.items():
        for window_id, hours in by_id.items():
            hours.sort()
            days[date]["windows"].append({
                "id": window_id,
                "start_hour": hours[0][0],
                "end_hour": hours[-1][0] + 1,
                "mean_grams_per_kwh": round(sum(g for _, g, _ in hours) / len(hours)),
                "grid_status": hours[0][2],
            })
        days[date]["windows"].sort(key=lambda w: w["mean_grams_per_kwh"])
    return list(days.values())
