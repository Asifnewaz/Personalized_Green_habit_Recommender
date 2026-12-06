"""Internal job triggers for the scheduler. Not exposed through the reverse proxy."""

import hmac

from fastapi import APIRouter, Depends, Header

from ..deps import Context, get_ctx
from ..errors import Problem
from ..r_client import RServiceError
from ..services import jobs

router = APIRouter(prefix="/internal/jobs", tags=["internal"], include_in_schema=False)


def _guard(x_internal_token: str = Header(""), ctx: Context = Depends(get_ctx)) -> Context:
    expected = ctx.settings.internal_token
    if not expected or not hmac.compare_digest(x_internal_token, expected):
        raise Problem(403, "forbidden", "Internal endpoint.")
    return ctx


@router.post("/nightly")
def nightly(ctx: Context = Depends(_guard)):
    return jobs.nightly(ctx)


@router.post("/grid")
def grid(ctx: Context = Depends(_guard)):
    try:
        return jobs.refresh_grid(ctx)
    except RServiceError as exc:
        raise Problem(503, "r_service_unavailable", str(exc), headers={"Retry-After": "300"})
