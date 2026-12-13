"""Check-ins, habit detail, green hours, dashboard, quick wins and impact.

These endpoints only read stored rows: check-ins, the R adherence results and
the R green-hour windows cached by the scheduled jobs. Nothing here fits a
model; aggregation is limited to counting and summing check-ins.
"""

from __future__ import annotations

from datetime import date, datetime, timedelta

from .. import catalogue
from ..config import BERLIN
from ..deps import Context
from ..errors import Problem
from . import plan as plan_service
from . import wg as wg_service

DAY_PARTS = {"morning": (6, 10), "midday": (10, 14), "afternoon": (14, 18), "evening": (18, 22), "night": (22, 30)}
TYPICAL_DAYS = 66


def monday(d: date) -> date:
    return d - timedelta(days=d.weekday())


def _hour_in_windows(day: dict | None, hour: int) -> bool | None:
    if not day or not day.get("windows"):
        return None
    return any(w["start_hour"] <= hour < w["end_hour"] for w in day["windows"])


# ---------------------------------------------------------------------------
# Check-ins
# ---------------------------------------------------------------------------

def check_in(ctx: Context, user_id: str, code: str, day: date, occurred_at: datetime | None) -> dict:
    habit = catalogue.get(code)
    if habit is None:
        raise Problem(404, "habit_not_found", f"Unknown habit {code}.")
    today = ctx.today()
    if not (today - timedelta(days=2) <= day <= today):
        raise Problem(422, "check_in_out_of_range", "Only today and the previous 2 days can be checked in.",
                      errors=[{"field": "date", "code": "check_in_out_of_range"}])
    statuses = plan_service.effective_statuses(ctx, user_id, today)
    if statuses.get(code) not in plan_service.ACTIVE:
        raise Problem(409, "habit_not_active", "Start the habit before checking in.")

    state = "done"
    if habit["category"] == "timing" and occurred_at is not None:
        local = occurred_at.astimezone(BERLIN)
        in_window = _hour_in_windows(ctx.repo.get_grid_day(local.date().isoformat()), local.hour)
        if in_window is False:
            state = "partial"
    co2 = plan_service.co2_per_check_in(ctx, user_id, code) if state == "done" else None
    ctx.repo.upsert_check_in({
        "user_id": user_id, "code": code, "date": day.isoformat(),
        "occurred_at": occurred_at.isoformat() if occurred_at else None,
        "state": state, "co2_saved_kg": co2,
    })
    return {"state": state, "co2_saved_kg": co2, "streak": _streak(ctx, user_id, habit, day)}


def undo_check_in(ctx: Context, user_id: str, code: str, day: date) -> None:
    if catalogue.get(code) is None:
        raise Problem(404, "habit_not_found", f"Unknown habit {code}.")
    if not ctx.repo.delete_check_in(user_id, code, day.isoformat()):
        raise Problem(404, "check_in_not_found", "No check-in for that day.")


def _streak(ctx: Context, user_id: str, habit: dict, day: date) -> int:
    """Consecutive days (daily habits) or weeks (weekly habits) with a check-in, ending at `day`."""
    dates = {date.fromisoformat(r["date"]) for r in ctx.repo.list_check_ins([user_id], habit["code"])}
    weekly = habit["checkins_per_week"] < 7
    if weekly:
        weeks = {monday(d) for d in dates}
        cursor, step = monday(day), timedelta(weeks=1)
        pool = weeks
    else:
        cursor, step, pool = day, timedelta(days=1), dates
    streak = 0
    while cursor in pool:
        streak += 1
        cursor -= step
    return streak


# ---------------------------------------------------------------------------
# Habit detail (03)
# ---------------------------------------------------------------------------

def habit_detail(ctx: Context, user_id: str, code: str) -> dict:
    habit = catalogue.get(code)
    if habit is None:
        raise Problem(404, "habit_not_found", f"Unknown habit {code}.")
    today = ctx.today()
    statuses = plan_service.effective_statuses(ctx, user_id, today)
    record = ctx.repo.get_user_habits(user_id).get(code) or {}
    started_on = record.get("started_on") if statuses.get(code) in plan_service.ACTIVE else None

    week_starts = [monday(today) - timedelta(weeks=i) for i in (3, 2, 1, 0)]
    rows = ctx.repo.list_check_ins([user_id], code, week_starts[0].isoformat(), today.isoformat())
    by_date = {r["date"]: r["state"] for r in rows}
    grid = [[by_date.get((ws + timedelta(days=i)).isoformat(), "none") for i in range(7)] for ws in week_starts]

    adherence = ctx.repo.get_adherence(user_id).get(code)
    current_stage = 1 if adherence and adherence.get("prompt_action") == "fade" else 0
    return {
        "code": code,
        "status": statuses.get(code),
        "started_on": started_on,
        # Interim: R's rolling 2-week adherence rate until R exposes a Lally-style automaticity score.
        "automaticity": adherence.get("rolling_2wk_rate") if adherence else None,
        "day": (today - date.fromisoformat(started_on)).days + 1 if started_on else None,
        "typical_days": TYPICAL_DAYS,
        "check_ins": {"week_starts": [w.isoformat() for w in week_starts], "grid": grid},
        "reminder_stages": [
            {"frequency_per_week": 3, "period": "weeks_1_2", "is_current": current_stage == 0},
            {"frequency_per_week": 1, "period": "now", "is_current": current_stage == 1},
            {"frequency_per_week": 0, "period": "soon", "is_current": False},
        ],
        "adherence": ({"status": adherence.get("status"), "prompt_action": adherence.get("prompt_action"),
                       "method": "R opportunity-based adherence"} if adherence else None),
        # R does not run before/after tests yet; null until it does (section 5.5).
        "effect": None,
    }


# ---------------------------------------------------------------------------
# Green hours (04)
# ---------------------------------------------------------------------------

def grid_intensity(ctx: Context, day: date) -> dict:
    record = ctx.repo.get_grid_day(day.isoformat())
    if record is None:
        raise Problem(503, "grid_data_not_ready", "No CO2 intensity data for this date yet.",
                      headers={"Retry-After": "3600"})
    return {
        "date": record["date"], "timezone": "Europe/Berlin", "kind": record["kind"],
        "source": record["source"], "generated_at": record["generated_at"],
        "grams_per_kwh": record["grams_per_kwh"],
    }


def _home_hours(slots: list[dict], day: date) -> set[int]:
    day_type = "weekend" if day.weekday() >= 5 else "weekdays"
    hours: set[int] = set()
    for slot in slots:
        if slot["days"] == day_type:
            start, end = DAY_PARTS[slot["part"]]
            hours.update(h % 24 for h in range(start, end))
    return hours


def _active_timing_habits(ctx: Context, user_id: str) -> list[dict]:
    statuses = plan_service.effective_statuses(ctx, user_id, ctx.today())
    appliances = (ctx.repo.get_profile(user_id) or {}).get("appliances")
    return [h for h in catalogue.all_habits()
            if h["category"] == "timing" and statuses.get(h["code"]) in plan_service.ACTIVE
            and catalogue.owns_required_appliance(h, appliances)]


def personal_green_hours(ctx: Context, user_id: str, day: date) -> dict:
    profile = ctx.repo.get_profile(user_id) or {}
    slots = profile.get("home_slots")
    grid = ctx.repo.get_grid_day(day.isoformat())
    window = None
    if slots and grid:
        home = _home_hours(slots, day)
        for w in grid["windows"]:  # sorted cleanest first by R
            if any(h in home for h in range(w["start_hour"], w["end_hour"])):
                window = {k: w[k] for k in ("start_hour", "end_hour", "mean_grams_per_kwh")}
                break
    suggestions = []
    if window:
        for i, habit in enumerate(_active_timing_habits(ctx, user_id)):
            hour = min(window["start_hour"] + i, window["end_hour"] - 1)
            suggestions.append({"code": habit["code"], "title": habit["short_name"].capitalize(),
                                "detail": f"Green window {window['start_hour']:02d}:00–{window['end_hour']:02d}:00",
                                "time": f"{hour:02d}:00"})
    return {"date": day.isoformat(), "window": window, "suggestions": suggestions}


# ---------------------------------------------------------------------------
# Home dashboard (01)
# ---------------------------------------------------------------------------

def _co2_by_date(rows: list[dict]) -> dict[str, float]:
    out: dict[str, float] = {}
    for r in rows:
        out[r["date"]] = out.get(r["date"], 0.0) + (r.get("co2_saved_kg") or 0.0)
    return out


def dashboard(ctx: Context, user: dict) -> dict:
    user_id = user["id"]
    now = ctx.now()
    today = now.date()
    week = monday(today)
    rows = ctx.repo.list_check_ins([user_id], start=(week - timedelta(weeks=1)).isoformat(), end=today.isoformat())
    per_day = _co2_by_date(rows)
    daily = [round(per_day.get((week + timedelta(days=i)).isoformat(), 0.0), 2)
             if week + timedelta(days=i) <= today else None for i in range(7)]
    this_week = sum(d for d in daily if d is not None)
    last_week = sum(per_day.get((week - timedelta(days=7 - i)).isoformat(), 0.0) for i in range(7))

    green_window = None
    grid = ctx.repo.get_grid_day(today.isoformat())
    timing = _active_timing_habits(ctx, user_id)
    if grid:
        upcoming = [w for w in grid["windows"] if w["end_hour"] > now.hour]
        if upcoming:
            w = upcoming[0]
            green_window = {"ends_at": f"{w['end_hour'] % 24:02d}:00", "starts_at": f"{w['start_hour']:02d}:00",
                            "habit_code": timing[0]["code"] if timing else None,
                            "habit_short_name": timing[0]["short_name"] if timing else None}

    statuses = plan_service.effective_statuses(ctx, user_id, today)
    records = ctx.repo.get_user_habits(user_id)
    active = sorted((c for c, s in statuses.items() if s in plan_service.ACTIVE),
                    key=lambda c: records[c].get("started_on") or "", reverse=True)
    in_progress = None
    if active:
        detail = habit_detail(ctx, user_id, active[0])
        in_progress = {"code": active[0], "title": catalogue.get(active[0])["title"], "day": detail["day"],
                       "automaticity": detail["automaticity"], "typical_days": TYPICAL_DAYS}

    next_habit = None
    if ctx.repo.get_profile(user_id):
        nxt = plan_service.plan_view(ctx, user_id)["next"]
        if nxt:
            next_habit = {"code": nxt["code"], "short_name": catalogue.get(nxt["code"])["short_name"],
                          "reason": nxt["reasons"][0] if nxt["reasons"] else None}

    wg = wg_service.current_wg(ctx, user_id)
    return {
        "user_name": user["name"],
        "wg_name": wg["name"] if wg else None,
        "weekly_change_kg": round(-this_week, 2),
        "improvement_vs_last_week": round((this_week - last_week) / last_week, 2) if last_week > 0 else None,
        "daily_kg": daily,
        "green_window": green_window,
        "habit_in_progress": in_progress,
        "next_habit": next_habit,
    }


# ---------------------------------------------------------------------------
# Quick wins (06)
# ---------------------------------------------------------------------------

def _plan_start(ctx: Context, user_id: str) -> date | None:
    profile = ctx.repo.get_profile(user_id)
    return date.fromisoformat(profile["created_on"]) if profile else None


def quick_wins(ctx: Context, user_id: str) -> dict:
    done = ctx.repo.get_quick_wins(user_id)
    if wg_service.agreement_fully_signed(ctx, user_id):
        done.setdefault("H22", ctx.today().isoformat())
    start = _plan_start(ctx, user_id)
    items = []
    for habit in (h for h in catalogue.all_habits() if h["category"] == "one_time"):
        item = {"code": habit["code"], "title": habit["title"], "detail": habit.get("detail"),
                "done": habit["code"] in done}
        if habit.get("badge"):
            item["badge"] = habit["badge"]
        if habit.get("opens_wg"):
            item["opens_wg"] = True
        if item["done"]:
            done_at = date.fromisoformat(done[habit["code"]])
            item["done_at"] = done_at.isoformat()
            item["done_week"] = max(1, (done_at - start).days // 7 + 1) if start else None
        items.append(item)
    return {"done_count": sum(i["done"] for i in items), "total": len(items), "items": items}


def set_quick_win(ctx: Context, user_id: str, code: str, is_done: bool) -> dict:
    habit = catalogue.get(code)
    if habit is None or habit["category"] != "one_time":
        raise Problem(404, "quick_win_not_found", f"{code} is not a one-time action.")
    if code == "H22":
        raise Problem(409, "managed_by_wg", "H22 is done when every flatmate signs the WG agreement.")
    current = ctx.repo.get_quick_wins(user_id)
    if is_done and code not in current:
        ctx.repo.set_quick_win(user_id, code, ctx.today().isoformat())
    elif not is_done:
        ctx.repo.set_quick_win(user_id, code, None)
    return quick_wins(ctx, user_id)


# ---------------------------------------------------------------------------
# Impact (08)
# ---------------------------------------------------------------------------

def impact(ctx: Context, user_id: str) -> dict:
    today = ctx.today()
    start = _plan_start(ctx, user_id)
    statuses = plan_service.effective_statuses(ctx, user_id, today)
    rows = ctx.repo.list_check_ins([user_id])
    qw = quick_wins(ctx, user_id)
    return {
        "weeks": ((today - start).days // 7 + 1) if start else 0,
        "co2_saved_kg": round(sum(r.get("co2_saved_kg") or 0.0 for r in rows), 1),
        "automatic_habits": sum(s == "automatic" for s in statuses.values()),
        "habits_in_progress": sum(s == "active" for s in statuses.values()),
        "quick_wins": {"done": qw["done_count"], "total": qw["total"]},
        # Before/after comparisons and user types come from R once those models are exposed.
        "comparisons": [],
        "user_type": None,
    }
