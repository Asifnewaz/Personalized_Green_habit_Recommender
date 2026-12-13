"""Personal plan: R recommendations, habit statuses, start / dismiss."""

from __future__ import annotations

import logging
from datetime import date, timedelta

from .. import catalogue
from ..deps import Context
from ..errors import Problem
from ..r_client import RServiceError, from_r_recommendations, to_r_profile

log = logging.getLogger(__name__)

# Order used only when R cannot be reached (API_REQUIREMENTS.md 5.3: never block onboarding).
FALLBACK_ORDER = ["H05", "H07", "H01", "H09", "H14", "H02", "H03", "H12", "H08", "H04"]
ACTIVE = ("active", "automatic")


def _level(relevance) -> int:
    if relevance is None:
        return 1
    return 3 if relevance >= 0.66 else 2 if relevance >= 0.33 else 1


def _fallback_items(profile: dict) -> list[dict]:
    items = []
    for code in FALLBACK_ORDER:
        habit = catalogue.get(code)
        if habit and catalogue.owns_required_appliance(habit, profile.get("appliances")):
            items.append({"code": code, "relevance": None, "co2_kg_per_year": None, "why_this": None})
    return items


def refresh_recommendations(ctx: Context, user_id: str) -> dict:
    """Ask R for a ranking (or use the rule-based fallback) and store it."""
    profile = ctx.repo.get_profile(user_id)
    if profile is None:
        raise Problem(404, "no_profile", "Complete the questionnaire first.")
    user_habits = ctx.repo.get_user_habits(user_id)
    done_one_time = list(ctx.repo.get_quick_wins(user_id).keys())
    try:
        body = ctx.r.recommendations(to_r_profile(profile, user_habits, done_one_time))
        rec = {**from_r_recommendations(body), "fallback": False}
    except RServiceError as exc:
        log.warning("R recommendations unavailable, using fallback: %s", exc)
        rec = {"model_source": "rule_based_fallback", "forecast_source": None,
               "items": _fallback_items(profile), "fallback": True}
    rec["computed_at"] = ctx.now().isoformat()
    ctx.repo.save_recommendations(user_id, rec)
    return rec


def _reason(item: dict) -> dict:
    if item.get("why_this"):
        params = {}
        if item.get("co2_kg_per_year") is not None:
            params["co2_kg_per_year"] = item["co2_kg_per_year"]
        return {"reason_code": "r_recommender", "params": params, "text": item["why_this"]}
    return {"reason_code": "rule_based_fallback", "params": {},
            "text": "Suggested while the personalised ranking is unavailable"}


def _savings(item: dict) -> dict | None:
    if item.get("co2_kg_per_year") is None:
        return None
    return {"co2_kg_per_month": round(item["co2_kg_per_year"] / 12, 2)}


def plan_summary(ctx: Context, user_id: str) -> dict:
    rec = ctx.repo.get_recommendations(user_id) or refresh_recommendations(ctx, user_id)
    first = []
    for item in rec["items"]:
        habit = catalogue.get(item["code"])
        if habit["category"] == "one_time":
            continue  # one-time actions live on the Quick wins screen
        first.append({
            "code": habit["code"], "title": habit["title"], "strength": _level(item.get("relevance")),
            "reason": _reason(item), "savings": _savings(item),
        })
        if len(first) == 5:
            break
    headline = f"Your plan starts with: {first[0]['title']}." if first else "Your plan is ready."
    return {
        # k-means user types are not exposed by the R service yet (POST /cluster/assign).
        "user_type": None,
        "headline": headline,
        "explanation": ("Ranked for your home by the R recommender." if not rec["fallback"]
                        else "A starter plan. It will be personalised as soon as the analytics service is back."),
        "footprint_kg_per_month": None,
        "similar_wgs_kg_per_month": None,
        "first_habits": first,
        "model_source": rec["model_source"],
        "fallback": rec["fallback"],
    }


def effective_statuses(ctx: Context, user_id: str, today: date) -> dict[str, str]:
    """Stored statuses, with expired dismissals dropped and stable habits shown as automatic."""
    adherence = ctx.repo.get_adherence(user_id)
    out = {}
    for code, record in ctx.repo.get_user_habits(user_id).items():
        status = record["status"]
        if status == "dismissed" and record.get("dismissed_until") and record["dismissed_until"] <= today.isoformat():
            continue
        if status == "active" and adherence.get(code, {}).get("status") == "stable":
            status = "automatic"
        out[code] = status
    return out


def _candidates(ctx: Context, user_id: str, statuses: dict[str, str]) -> list[dict]:
    """Plan candidates: R order first, then other suitable habits; skips active/dismissed/one-time."""
    rec = ctx.repo.get_recommendations(user_id) or {"items": []}
    profile = ctx.repo.get_profile(user_id) or {}
    seen, out = set(), []
    for item in rec["items"] + [{"code": h["code"]} for h in catalogue.all_habits()]:
        code = item["code"]
        habit = catalogue.get(code)
        if code in seen or habit is None or habit["category"] == "one_time" or code in statuses:
            continue
        if not catalogue.owns_required_appliance(habit, profile.get("appliances")):
            continue
        seen.add(code)
        out.append({**item, "habit": habit})
    return out


def plan_view(ctx: Context, user_id: str) -> dict:
    today = ctx.today()
    statuses = effective_statuses(ctx, user_id, today)
    candidates = _candidates(ctx, user_id, statuses)
    nxt = None
    if candidates:
        top = candidates[0]
        habit = top["habit"]
        reasons = [_reason(top)] if top.get("why_this") or top.get("relevance") is None else []
        for pair in habit["pairs_with"]:
            if statuses.get(pair) in ACTIVE:
                pair_title = catalogue.get(pair)["title"]
                reasons.append({"reason_code": "pairs_with", "params": {"code": pair},
                                "text": f"Pairs with {pair} · {pair_title}"})
        nxt = {
            "code": habit["code"], "title": habit["title"], "category": habit["category"],
            "topic": habit["topic"], "reasons": reasons, "impact": habit["impact"],
            "effort": habit["effort"], "timing": None,
        }
        statuses[habit["code"]] = "next"
    alternatives = []
    for cand in candidates[1:4]:
        habit = cand["habit"]
        paired = next((p for p in habit["pairs_with"] if statuses.get(p) in ACTIVE), None)
        detail = f"Pairs with {paired}" if paired else f"{habit['category'].replace('_', ' ').capitalize()} · {habit['topic']}"
        alternatives.append({"code": habit["code"], "title": habit["title"], "detail": detail,
                             "fit": _level(cand.get("relevance"))})
    return {"next": nxt, "alternatives": alternatives, "statuses": statuses}


def _require_plan_habit(ctx: Context, user_id: str, code: str) -> dict:
    habit = catalogue.get(code)
    if habit is None:
        raise Problem(404, "habit_not_found", f"Unknown habit {code}.")
    if habit["category"] == "one_time":
        raise Problem(409, "one_time_habit", "One-time actions are handled on the Quick wins screen.")
    if ctx.repo.get_profile(user_id) is None:
        raise Problem(404, "no_profile", "Complete the questionnaire first.")
    return habit


def start_habit(ctx: Context, user_id: str, code: str) -> dict:
    _require_plan_habit(ctx, user_id, code)
    today = ctx.today()
    statuses = effective_statuses(ctx, user_id, today)
    if statuses.get(code) not in ACTIVE:  # idempotent: starting an active habit is a no-op
        active = [c for c, s in statuses.items() if s in ACTIVE]
        if len(active) >= ctx.settings.max_active_habits:
            raise Problem(409, "too_many_active_habits",
                          f"At most {ctx.settings.max_active_habits} habits can be active at once.")
        rec = ctx.repo.get_recommendations(user_id) or {"items": []}
        item = next((i for i in rec["items"] if i["code"] == code), {})
        # Keep R's estimate: R stops ranking a habit once it is active.
        ctx.repo.save_user_habit(user_id, code, {"status": "active", "started_on": today.isoformat(),
                                                  "dismissed_until": None,
                                                  "co2_kg_per_year": item.get("co2_kg_per_year")})
    return plan_view(ctx, user_id)


def dismiss_habit(ctx: Context, user_id: str, code: str) -> dict:
    _require_plan_habit(ctx, user_id, code)
    until = ctx.today() + timedelta(days=ctx.settings.dismiss_days)
    ctx.repo.save_user_habit(user_id, code, {"status": "dismissed", "started_on": None,
                                              "dismissed_until": until.isoformat()})
    return plan_view(ctx, user_id)


def co2_per_check_in(ctx: Context, user_id: str, code: str) -> float | None:
    """CO2 per check-in from R's per-user estimate (kg/year) and the habit's frequency."""
    habit = catalogue.get(code)
    per_year = (ctx.repo.get_user_habits(user_id).get(code) or {}).get("co2_kg_per_year")
    if per_year is None or not habit["checkins_per_week"]:
        return None
    return round(per_year / (habit["checkins_per_week"] * 52), 3)


def save_profile(ctx: Context, user_id: str, answers: dict) -> dict:
    """Store O1-O6 answers (privacy rules of section 3) and return the O7 plan summary."""
    from .account import update_settings

    consent = answers.pop("shares_check_ins_anonymously")
    update_settings(ctx, user_id, {"improve_recommendations": consent})  # same consent as screen 09
    postcode = answers.pop("postcode", None) or ""
    answers["postcode_region"] = postcode[:2] or None
    appliances = answers.get("appliances") or []
    if "washer" not in appliances:
        answers["laundry_loads_per_week"] = None
    if "dishwasher" not in appliances:
        answers["dishwasher_runs_per_week"] = None
    if not consent:
        answers["home_slots"] = None  # home hours stay on the phone unless the user opted in
    existing = ctx.repo.get_profile(user_id)
    answers["created_on"] = existing["created_on"] if existing else ctx.today().isoformat()
    answers["updated_at"] = ctx.now().isoformat()
    ctx.repo.save_profile(user_id, answers)
    refresh_recommendations(ctx, user_id)
    return plan_summary(ctx, user_id)
