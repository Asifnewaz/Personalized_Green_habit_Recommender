"""FastAPI application factory.

Run locally:  uvicorn app.main:app --reload   (from Software/backend)
"""

from __future__ import annotations

import hashlib
import time
from typing import Callable

from fastapi import FastAPI, Request
from fastapi.responses import Response

from . import errors
from .config import Settings
from .deps import Context
from .r_client import HttpRAnalytics, RAnalytics
from .repository import Repository, make_repository
from .routers import auth, internal, me, public, wgs


def create_app(settings: Settings | None = None, repo: Repository | None = None,
               r: RAnalytics | None = None, clock: Callable | None = None) -> FastAPI:
    settings = settings or Settings()
    ctx = Context(
        settings=settings,
        repo=repo or make_repository(settings),
        r=r or HttpRAnalytics(settings.r_service_url, settings.r_timeout_s),
    )
    if clock is not None:
        ctx.clock = clock

    app = FastAPI(title="Home Energy Coach API", version="0.1.0",
                  description="Public REST API for the Home Energy Coach app (Software/backend/API_REQUIREMENTS.md).")
    app.state.ctx = ctx
    errors.install(app)

    @app.middleware("http")
    async def measure_and_etag(request: Request, call_next):
        cpu0, wall0 = time.process_time(), time.perf_counter()
        response = await call_next(request)
        body = b""
        async for chunk in response.body_iterator:
            body += chunk
        headers = dict(response.headers)
        status = response.status_code
        # ETag / If-None-Match on successful GETs (section 2).
        if request.method == "GET" and status == 200:
            etag = 'W/"' + hashlib.sha256(body).hexdigest()[:32] + '"'
            headers["etag"] = etag
            if request.headers.get("if-none-match") == etag:
                headers.pop("content-length", None)
                body, status = b"", 304
        route = request.scope.get("route")
        ctx.repo.record_metric({
            "route": getattr(route, "path", request.url.path), "method": request.method, "status": status,
            "cpu_ms": (time.process_time() - cpu0) * 1000, "wall_ms": (time.perf_counter() - wall0) * 1000,
            "bytes": len(body),
        })
        if status == 304:
            return Response(status_code=304, headers={k: v for k, v in headers.items() if k != "content-type"})
        return Response(content=body, status_code=status, headers=headers, media_type=response.media_type)

    for router in (auth.router, me.router, wgs.router, public.router):
        app.include_router(router, prefix="/v1")
    app.include_router(internal.router)

    @app.on_event("shutdown")
    def close_store() -> None:  # writes buffered request metrics and closes database connections
        close = getattr(ctx.repo, "close", None)
        if close:
            close()

    return app


app = create_app()
