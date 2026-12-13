"""WG endpoints (section 5.9)."""

from fastapi import APIRouter, Depends, Response

from ..deps import Context, current_user, get_ctx
from ..schemas import AgreementIn, WGCreateIn, WGJoinIn
from ..services import wg

router = APIRouter(prefix="/wgs", tags=["wg"])


@router.post("", status_code=201)
def create(body: WGCreateIn, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return wg.create_wg(ctx, user["id"], body.name)


@router.post("/join")
def join(body: WGJoinIn, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return wg.join_wg(ctx, user["id"], body.invite_code)


@router.get("/current")
def current(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return wg.overview(ctx, user["id"])


@router.post("/current/leave", status_code=204)
def leave(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    wg.leave_wg(ctx, user["id"])
    return Response(status_code=204)


@router.post("/current/invite-code/rotate")
def rotate(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return wg.rotate_invite(ctx, user["id"])


@router.put("/current/agreement")
def set_agreement(body: AgreementIn, user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return wg.set_agreement(ctx, user["id"], [r.model_dump() for r in body.rules])


@router.post("/current/agreement/sign")
def sign(user=Depends(current_user), ctx: Context = Depends(get_ctx)):
    return wg.sign_agreement(ctx, user["id"])
