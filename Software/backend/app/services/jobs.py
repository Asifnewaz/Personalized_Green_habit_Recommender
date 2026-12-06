"""Scheduled jobs (section 6.1). They move data between the store and R.

* refresh_grid    - after R's daily forecast: cache R's /green-hours snapshot.
* nightly         - run R's nightly batch, then refresh grid data,
                    per-user recommendations and adherence scores.

Run them from a scheduler with `python -m app.jobs nightly|grid` or through
the internal HTTP endpoints.
"""

from __future__ import annotations

import logging
from datetime import date, timedelta

from .. import catalogue
from ..deps import Context
from ..r_client import RServiceError, parse_green_hours
from . import plan as plan_service
from .progress import monday

log = logging.getLogger(__name__)
ADHERENCE_WEEKS = 8


def refresh_grid(ctx: Context) -> dict:
    body = ctx.r.green_hours()
    days = parse_green_hours(body)
    for day in days:
        existing = ctx.repo.get_grid_day(day["date"])
        if existing:  # keep hours from an earlier snapshot that the new one does not cover
            day["grams_per_kwh"] = [new if new is not None else old
                                    for new, old in zip(day["grams_per_kwh"], existing["grams_per_kwh"])]
            if not day["windows"]:
                day["windows"] = existing["windows"]
        ctx.repo.save_grid_day(day)
    ctx.repo.set_meta("grid_updated_at", ctx.now().isoformat())
    return {"days": [d["date"] for d in days], "is_stale": bool(body.get("is_stale"))}


def adherence_rows(ctx: Context, user_id: str, today: date) -> list[dict]:
    """Weekly opportunity rows for R's evaluate_habit_adherence() (completed weeks only)."""
    rows = []
    this_week = monday(today)
    for code, record in ctx.repo.get_user_habits(user_id).items():
        habit = catalogue.get(code)
        if record["status"] != "active" or not record.get("started_on") or not habit["checkins_per_week"]:
            continue
        first = max(monday(date.fromisoformat(record["started_on"])), this_week - timedelta(weeks=ADHERENCE_WEEKS))
        checkins = ctx.repo.list_check_ins([user_id], code, first.isoformat(), (this_week - timedelta(days=1)).isoformat())
        week = first
        while week < this_week:
            end = week + timedelta(days=6)
            done = sum(1 for c in checkins if week.isoformat() <= c["date"] <= end.isoformat())
            rows.append({"user_id": user_id, "habit_id": code, "week_start": week.isoformat(),
                         "due_opportunities": habit["checkins_per_week"], "completed_opportunities": done})
            week += timedelta(weeks=1)
    return rows


def refresh_adherence(ctx: Context) -> int:
    today = ctx.today()
    rows = [r for uid in ctx.repo.list_user_ids() for r in adherence_rows(ctx, uid, today)]
    if not rows:
        return 0
    trends = ctx.r.habit_trends(rows)
    for t in trends:
        ctx.repo.save_adherence(t["user_id"], t["habit_id"], {
            "status": t.get("status"), "prompt_action": t.get("prompt_action"),
            "rolling_2wk_rate": t.get("rolling_2wk_rate"), "weeks_tracked": t.get("weeks_tracked"),
            "computed_at": ctx.now().isoformat(),
        })
    return len(trends)


def nightly(ctx: Context) -> dict:
    report: dict = {}
    try:
        report["r_batch"] = ctx.r.run_nightly()
    except RServiceError as exc:
        report["r_batch"] = {"status": "error", "message": str(exc)}
    try:
        report["grid"] = refresh_grid(ctx)
    except RServiceError as exc:
        report["grid"] = {"status": "error", "message": str(exc)}
    refreshed = 0
    for uid in ctx.repo.list_user_ids():
        if ctx.repo.get_profile(uid):
            plan_service.refresh_recommendations(ctx, uid)
            refreshed += 1
    report["recommendations_refreshed"] = refreshed
    try:
        report["adherence_scored"] = refresh_adherence(ctx)
    except RServiceError as exc:
        report["adherence_scored"] = {"status": "error", "message": str(exc)}
    ctx.repo.set_meta("nightly_last_run", {"at": ctx.now().isoformat(), "report": report})
    return report
