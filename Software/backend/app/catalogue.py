"""Habit catalogue (static seed data, served by GET /habits)."""

from __future__ import annotations

import json
from functools import lru_cache
from pathlib import Path

DATA_DIR = Path(__file__).parent / "data"


@lru_cache
def load() -> dict:
    with open(DATA_DIR / "habits.json", encoding="utf-8") as fh:
        return json.load(fh)


def all_habits() -> list[dict]:
    return load()["habits"]


def version() -> str:
    return load()["version"]


def get(code: str) -> dict | None:
    return next((h for h in all_habits() if h["code"] == code), None)


def by_r_id(r_habit_id: str) -> dict | None:
    return next((h for h in all_habits() if h["r_habit_id"] == r_habit_id), None)


def public_view(habit: dict) -> dict:
    """Shape of one habit in GET /habits (section 5.4)."""
    return {
        "code": habit["code"],
        "title": habit["title"],
        "category": habit["category"],
        "topic": habit["topic"],
        "effort": habit["effort"],
        "impact": habit["impact"],
        # Savings come from the R catalogue once R exposes them per habit.
        "savings": habit.get("savings"),
        "metric": habit["metric"],
        "pairs_with": habit["pairs_with"],
    }


def owns_required_appliance(habit: dict, appliances: list[str] | None) -> bool:
    need = habit.get("requires_appliance")
    if need is None:
        return True
    return appliances is not None and need in appliances
