"""Public data and operations endpoints (sections 5.4, 5.6, 5.11, 5.12)."""

import json
import statistics
from datetime import date, datetime, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, Path, Query, Response

from .. import catalogue
from ..catalogue import DATA_DIR
from ..deps import Context, get_ctx
from ..errors import Problem
from ..r_client import RServiceError
from ..services import progress

router = APIRouter(tags=["public"])
DAY = 86400


@router.get("/habits")
def habits(response: Response):
    response.headers["Cache-Control"] = f"public, max-age={DAY}"
    return {"version": catalogue.version(), "habits": [catalogue.public_view(h) for h in catalogue.all_habits()]}


@router.get("/habits/{code}")
def habit(response: Response, code: str = Path(pattern=r"^H\d{2}$")):
    found = catalogue.get(code)
    if found is None:
        raise Problem(404, "habit_not_found", f"Unknown habit {code}.")
    response.headers["Cache-Control"] = f"public, max-age={DAY}"
    return catalogue.public_view(found)


@router.get("/grid/intensity")
def grid_intensity(response: Response, day: Optional[date] = Query(None, alias="date"),
                   ctx: Context = Depends(get_ctx)):
    body = progress.grid_intensity(ctx, day or ctx.today())
    response.headers["Cache-Control"] = "public, max-age=3600"
    return body


@router.get("/meta/green-software")
def green_software(response: Response, ctx: Context = Depends(get_ctx)):
    with open(DATA_DIR / "green_software.json", encoding="utf-8") as fh:
        report = json.load(fh)
    rows = ctx.repo.list_metrics()
    metrics = []
    if rows:
        metrics = [
            {"icon": "cpu", "title": "CPU per request", "unit": "ms", "change": None,
             "value": round(statistics.median(r["cpu_ms"] for r in rows), 2)},
            {"icon": "cloud", "title": "Response size", "unit": "KB", "change": None,
             "value": round(statistics.median(r["bytes"] for r in rows) / 1024, 2)},
            {"icon": "zap", "title": "Requests measured", "unit": "requests", "change": None, "value": len(rows)},
        ]
    response.headers["Cache-Control"] = "public, max-age=3600"
    return {"sprints": report["sprints"], "metrics": metrics, "changes": report["changes"]}


@router.get("/health")
def health():
    return {"status": "ok"}


@router.get("/ready")
def ready(response: Response, ctx: Context = Depends(get_ctx)):
    checks = {"store": True}
    try:
        ctx.r.health()
        checks["r_service"] = True
    except RServiceError:
        checks["r_service"] = False
    updated = ctx.repo.get_meta("grid_updated_at")
    checks["grid_data_fresh"] = bool(updated) and (
        ctx.now() - datetime.fromisoformat(updated) < timedelta(hours=ctx.settings.grid_max_age_hours))
    ok = all(checks.values())
    if not ok:
        response.status_code = 503
        response.headers["Retry-After"] = "60"
    return {"status": "ready" if ok else "not_ready", "checks": checks}


@router.get("/meta/app-config")
def app_config(ctx: Context = Depends(get_ctx)):
    return {"min_app_version": ctx.settings.min_app_version,
            "features": {"login_required": ctx.settings.login_required}}
