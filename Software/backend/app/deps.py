"""Shared request dependencies: the app context and the signed-in user."""

from __future__ import annotations

import threading
from collections import defaultdict, deque
from dataclasses import dataclass, field
from datetime import date, datetime
from typing import Callable

from fastapi import Depends, Request

from .config import Settings, berlin_now
from .errors import Problem
from .r_client import RAnalytics
from .repository import Repository
from .security import decode_access_token

DEFAULT_SETTINGS = {"share_progress_with_wg": True, "improve_recommendations": False, "reminders": True}


@dataclass
class Context:
    settings: Settings
    repo: Repository
    r: RAnalytics
    clock: Callable[[], datetime] = berlin_now
    # email -> timestamps of failed logins (rate limit, section 5.1)
    failed_logins: dict[str, deque] = field(default_factory=lambda: defaultdict(deque))
    lock: threading.Lock = field(default_factory=threading.Lock)

    def now(self) -> datetime:
        return self.clock()

    def today(self) -> date:
        return self.clock().date()

    def user_settings(self, user_id: str) -> dict:
        return {**DEFAULT_SETTINGS, **(self.repo.get_settings(user_id) or {})}


def get_ctx(request: Request) -> Context:
    return request.app.state.ctx


def current_user(request: Request, ctx: Context = Depends(get_ctx)) -> dict:
    header = request.headers.get("authorization", "")
    scheme, _, token = header.partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise Problem(401, "missing_token", "Bearer token required.")
    user_id = decode_access_token(token, ctx.settings.jwt_secret)
    user = ctx.repo.get_user(user_id) if user_id else None
    if user is None:
        raise Problem(401, "invalid_token", "Token is invalid or expired.")
    request.state.user_id = user["id"]
    return user
