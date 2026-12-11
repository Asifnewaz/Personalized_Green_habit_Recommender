"""Endpoints for the signed-in user (sections 5.2-5.8 and 5.10)."""

from datetime import date
from typing import Optional

from fastapi import APIRouter, Depends, Path, Query, Response

from ..deps import Context, current_user, get_ctx
from ..errors import Problem
from ..schemas import CheckInIn, ProfileIn, QuickWinIn, SettingsIn
from ..services import account, plan, progress

router = APIRouter(prefix="/me", tags=["me"])
HabitCode = Path(pattern=r"^H\d{2}$")


# ---- account and privacy (5.2) ------------------------------------------------
@router.get("")
def get_me(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return account.me(ctx, user)


@router.delete("", status_code=204)
def delete_me(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    account.delete(ctx, user["id"])
    return Response(status_code=204)


@router.get("/settings")
def get_settings(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return ctx.user_settings(user["id"])


@router.put("/settings")
def put_settings(body: SettingsIn, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return account.update_settings(ctx, user["id"], body.model_dump(exclude_none=True))


@router.get("/export")
def export(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return account.export(ctx, user)


# ---- questionnaire and plan (5.3, 5.4) ----------------------------------------
@router.put("/profile")
def put_profile(body: ProfileIn, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return plan.save_profile(ctx, user["id"], body.model_dump(mode="json"))


@router.get("/profile")
def get_profile(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    profile = ctx.repo.get_profile(user["id"])
    if profile is None:
        raise Problem(404, "no_profile", "Complete the questionnaire first.")
    return profile


@router.get("/plan/summary")
def plan_summary(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    if ctx.repo.get_profile(user["id"]) is None:
        raise Problem(404, "no_profile", "Complete the questionnaire first.")
    return plan.plan_summary(ctx, user["id"])


@router.get("/plan")
def get_plan(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    if ctx.repo.get_profile(user["id"]) is None:
        raise Problem(404, "no_profile", "Complete the questionnaire first.")
    return plan.plan_view(ctx, user["id"])


@router.post("/plan/habits/{code}/start")
def start(code: str = HabitCode, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return plan.start_habit(ctx, user["id"], code)


@router.post("/plan/habits/{code}/dismiss")
def dismiss(code: str = HabitCode, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return plan.dismiss_habit(ctx, user["id"], code)


# ---- habit detail and check-ins (5.5) -----------------------------------------
@router.get("/habits/{code}")
def habit_detail(code: str = HabitCode, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return progress.habit_detail(ctx, user["id"], code)


@router.put("/habits/{code}/check-ins/{day}")
def check_in(day: date, body: Optional[CheckInIn] = None, code: str = HabitCode,
             user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    occurred = body.occurred_at if body else None
    return progress.check_in(ctx, user["id"], code, day, occurred)


@router.delete("/habits/{code}/check-ins/{day}", status_code=204)
def undo_check_in(day: date, code: str = HabitCode, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    progress.undo_check_in(ctx, user["id"], code, day)
    return Response(status_code=204)


# ---- green hours, dashboard, quick wins, impact (5.6-5.8, 5.10) ----------------
@router.get("/green-hours")
def green_hours(day: Optional[date] = Query(None, alias="date"), user=Depends(current_user),
                ctx: Context = Depends(get_ctx)):
    return progress.personal_green_hours(ctx, user["id"], day or ctx.today())


@router.get("/dashboard")
def dashboard(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return progress.dashboard(ctx, user)


@router.get("/quick-wins")
def quick_wins(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return progress.quick_wins(ctx, user["id"])


@router.put("/quick-wins/{code}")
def set_quick_win(body: QuickWinIn, code: str = HabitCode, user=Depends(current_user),
                  ctx: Context = Depends(get_ctx)):
    return progress.set_quick_win(ctx, user["id"], code, body.done)


@router.get("/impact")
def impact(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return progress.impact(ctx, user["id"])
