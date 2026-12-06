"""WG (shared flat): membership, invite codes, agreement and monthly challenge."""

from __future__ import annotations

import calendar
import secrets
import time
from collections import Counter
from datetime import date

from .. import catalogue
from ..deps import Context
from ..errors import Problem
from ..security import new_id

INVITE_WORDS = ["SONNE", "WIND", "MOND", "WALD", "WELLE", "BLATT", "LICHT", "STERN", "REGEN", "WOLKE"]
AVATAR_COLORS = ["green_soft", "lime", "card"]
DEFAULT_CHALLENGE_HABIT = "H01"


def _new_invite_code(ctx: Context) -> str:
    while True:
        code = f"{secrets.choice(INVITE_WORDS)}-{secrets.randbelow(90) + 10}"
        if ctx.repo.get_wg_by_invite(code) is None:
            return code


def current_wg(ctx: Context, user_id: str) -> dict | None:
    membership = ctx.repo.get_membership(user_id)
    return ctx.repo.get_wg(membership["wg_id"]) if membership else None


def _require_wg(ctx: Context, user_id: str) -> dict:
    wg = current_wg(ctx, user_id)
    if wg is None:
        raise Problem(404, "no_wg", "You are not in a WG.")
    return wg


def _add_member(ctx: Context, wg: dict, user_id: str) -> None:
    color = AVATAR_COLORS[wg["joined_count"] % len(AVATAR_COLORS)]
    wg["joined_count"] += 1
    ctx.repo.update_wg(wg)
    ctx.repo.add_member(user_id, {"wg_id": wg["id"], "joined_at": ctx.now().isoformat(),
                                  "seq": time.monotonic_ns(), "avatar_color": color})


def create_wg(ctx: Context, user_id: str, name: str) -> dict:
    if ctx.repo.get_membership(user_id):
        raise Problem(409, "already_in_wg", "Leave your current WG first.")
    wg = {"id": new_id("wg"), "name": name, "invite_code": _new_invite_code(ctx), "joined_count": 0,
          "created_at": ctx.now().isoformat(), "agreement": {"rules": [], "signed_by": []}, "challenges": {}}
    ctx.repo.add_wg(wg)
    _add_member(ctx, ctx.repo.get_wg(wg["id"]), user_id)
    return overview(ctx, user_id)


def find_by_invite(ctx: Context, invite_code: str) -> dict:
    wg = ctx.repo.get_wg_by_invite(invite_code)
    if wg is None:
        raise Problem(422, "invalid_invite_code", "This invite code is not valid.",
                      errors=[{"field": "invite_code", "code": "invalid_invite_code"}])
    if len(ctx.repo.list_members(wg["id"])) >= ctx.settings.max_wg_members:
        raise Problem(409, "wg_full", "This WG already has the maximum number of members.")
    return wg


def join_wg(ctx: Context, user_id: str, invite_code: str) -> dict:
    if ctx.repo.get_membership(user_id):
        raise Problem(409, "already_in_wg", "Leave your current WG first.")
    _add_member(ctx, find_by_invite(ctx, invite_code), user_id)
    return overview(ctx, user_id)


def leave_wg(ctx: Context, user_id: str) -> None:
    wg = _require_wg(ctx, user_id)
    ctx.repo.remove_member(user_id)
    if not ctx.repo.list_members(wg["id"]):
        ctx.repo.delete_wg(wg["id"])
        return
    wg["agreement"]["signed_by"] = [u for u in wg["agreement"]["signed_by"] if u != user_id]
    ctx.repo.update_wg(wg)


def rotate_invite(ctx: Context, user_id: str) -> dict:
    wg = _require_wg(ctx, user_id)
    wg["invite_code"] = _new_invite_code(ctx)
    ctx.repo.update_wg(wg)
    return overview(ctx, user_id)


def set_agreement(ctx: Context, user_id: str, rules: list[dict]) -> dict:
    wg = _require_wg(ctx, user_id)
    for rule in rules:
        if rule.get("habit_code") and catalogue.get(rule["habit_code"]) is None:
            raise Problem(422, "habit_not_found", f"Unknown habit {rule['habit_code']}.",
                          errors=[{"field": "rules.habit_code", "code": "habit_not_found"}])
    wg["agreement"] = {"rules": rules, "signed_by": []}
    ctx.repo.update_wg(wg)
    return overview(ctx, user_id)


def sign_agreement(ctx: Context, user_id: str) -> dict:
    wg = _require_wg(ctx, user_id)
    if not wg["agreement"]["rules"]:
        raise Problem(409, "no_agreement", "There is no agreement to sign yet.")
    if user_id not in wg["agreement"]["signed_by"]:
        wg["agreement"]["signed_by"].append(user_id)
        ctx.repo.update_wg(wg)
    return overview(ctx, user_id)


def agreement_fully_signed(ctx: Context, user_id: str) -> bool:
    wg = current_wg(ctx, user_id)
    if not wg or not wg["agreement"]["rules"]:
        return False
    members = {m["user_id"] for m in ctx.repo.list_members(wg["id"])}
    return members <= set(wg["agreement"]["signed_by"])


def _challenge(ctx: Context, wg: dict, member_ids: list[str]) -> dict:
    today = ctx.today()
    month = today.strftime("%Y-%m")
    challenge = wg["challenges"].get(month)
    if challenge is None:
        # The most common active timing habit in the WG (section 5.9), fixed for the month.
        counts: Counter = Counter()
        for uid in member_ids:
            for code, rec in ctx.repo.get_user_habits(uid).items():
                habit = catalogue.get(code)
                if rec["status"] == "active" and habit and habit["category"] == "timing":
                    counts[code] += 1
        code = counts.most_common(1)[0][0] if counts else DEFAULT_CHALLENGE_HABIT
        challenge = {"habit_code": code, "goal": ctx.settings.wg_challenge_goal}
        wg["challenges"][month] = challenge
        ctx.repo.update_wg(wg)
    last_day = date(today.year, today.month, calendar.monthrange(today.year, today.month)[1])
    rows = ctx.repo.list_check_ins(member_ids, challenge["habit_code"],
                                   today.replace(day=1).isoformat(), last_day.isoformat())
    per_member = Counter(r["user_id"] for r in rows if r["state"] == "done")
    habit = catalogue.get(challenge["habit_code"])
    return {
        "month": month, "ends_on": last_day.isoformat(), "days_left": (last_day - today).days,
        "habit_code": challenge["habit_code"], "title": f"{challenge['goal']} {habit['metric']}",
        "goal": challenge["goal"], "total": sum(per_member.values()),
        # Members who do not share progress are only counted in the total.
        "contributions": [{"member_id": uid, "count": per_member.get(uid, 0)} for uid in member_ids
                          if ctx.user_settings(uid)["share_progress_with_wg"]],
    }


def overview(ctx: Context, user_id: str) -> dict:
    wg = _require_wg(ctx, user_id)
    members = ctx.repo.list_members(wg["id"])
    member_ids = [m["user_id"] for m in members]
    out_members = []
    for m in members:
        user = ctx.repo.get_user(m["user_id"]) or {"name": ""}
        out_members.append({"id": m["user_id"], "name": user["name"], "avatar_color": m["avatar_color"],
                            "is_me": m["user_id"] == user_id})
    return {
        "id": wg["id"], "name": wg["name"], "invite_code": wg["invite_code"], "members": out_members,
        "challenge": _challenge(ctx, wg, member_ids),
        "agreement": {"code": "H22", "rules": wg["agreement"]["rules"], "signed_by": wg["agreement"]["signed_by"]},
    }
