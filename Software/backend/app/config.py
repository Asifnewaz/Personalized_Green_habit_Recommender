"""Runtime settings, read from environment variables."""

from __future__ import annotations

import os
import secrets
from dataclasses import dataclass, field
from datetime import datetime
from zoneinfo import ZoneInfo

BERLIN = ZoneInfo("Europe/Berlin")


def berlin_now() -> datetime:
    return datetime.now(BERLIN)


@dataclass
class Settings:
    # JWT signing secret. Must be set in any shared environment.
    jwt_secret: str = field(default_factory=lambda: os.getenv("HEC_JWT_SECRET") or secrets.token_hex(32))
    access_token_ttl_s: int = 15 * 60
    refresh_token_ttl_days: int = 30
    # Base URL of the internal R plumber service (r_service/plumber.R, port 8001).
    r_service_url: str = field(default_factory=lambda: os.getenv("HEC_R_SERVICE_URL", "http://localhost:8001"))
    r_timeout_s: float = float(os.getenv("HEC_R_TIMEOUT_S", "1.5"))
    # "memory", a postgresql:// URL, or a path to a JSON file used as a file-based store.
    # HEC_DATABASE_URL wins over HEC_STORE.
    store: str = field(default_factory=lambda: os.getenv("HEC_DATABASE_URL") or os.getenv("HEC_STORE", "memory"))
    # Shared secret for the internal job endpoints (scheduler only).
    internal_token: str = field(default_factory=lambda: os.getenv("HEC_INTERNAL_TOKEN", ""))
    terms_version: str = "2026-11"
    min_app_version: str = os.getenv("HEC_MIN_APP_VERSION", "1.0.0")
    login_required: bool = os.getenv("HEC_LOGIN_REQUIRED", "true").lower() == "true"
    max_active_habits: int = 3
    dismiss_days: int = 14
    max_wg_members: int = 10
    wg_challenge_goal: int = 30
    grid_max_age_hours: int = 26
