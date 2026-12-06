"""Authentication (section 5.1)."""

from fastapi import APIRouter, Depends, Response

from ..deps import Context, get_ctx
from ..errors import Problem
from ..schemas import LoginIn, RefreshIn, RegisterIn
from ..services import account

router = APIRouter(prefix="/auth", tags=["auth"])


@router.post("/register", status_code=201)
def register(body: RegisterIn, ctx: Context = Depends(get_ctx)):
    return account.register(ctx, body.name, body.email, body.password, body.invite_code, body.terms_version)


@router.post("/login")
def login(body: LoginIn, ctx: Context = Depends(get_ctx)):
    return account.login(ctx, body.email, body.password)


@router.post("/refresh")
def refresh(body: RefreshIn, ctx: Context = Depends(get_ctx)):
    return account.refresh(ctx, body.refresh_token)


@router.post("/logout", status_code=204)
def logout(body: RefreshIn, ctx: Context = Depends(get_ctx)):
    account.logout(ctx, body.refresh_token)
    return Response(status_code=204)


@router.post("/password-reset")
def password_reset():
    # Reserved path: there is no design for password reset yet (section 9, question 5).
    raise Problem(501, "not_implemented", "Password reset is not available yet.")
