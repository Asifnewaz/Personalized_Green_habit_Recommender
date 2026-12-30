"""Runtime settings.

Values come from config.ini (copy config.example.ini and fill it in). Environment
variables override the file, which is useful for tests and deployment:

    file key                    environment variable
    [database] url              HEC_DATABASE_URL   (PostgreSQL connection string of the app_api role)
    [security] jwt_secret       HEC_JWT_SECRET
    [security] internal_token   HEC_INTERNAL_TOKEN
    [r_service] url             HEC_R_SERVICE_URL
    [r_service] timeout_seconds HEC_R_TIMEOUT_S
    [app] min_app_version       HEC_MIN_APP_VERSION
    [app] login_required        HEC_LOGIN_REQUIRED
"""

from __future__ import annotations

import configparser
import os
import secrets
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

BERLIN = ZoneInfo("Europe/Berlin")
BACKEND_DIR = Path(__file__).resolve().parent.parent
DEFAULT_CONFIG = BACKEND_DIR / "config.ini"


def berlin_now() -> datetime:
    return datetime.now(BERLIN)


def _load_ini() -> configparser.ConfigParser:
    parser = configparser.ConfigParser(interpolation=None)  # values such as connection strings are literal
    path = Path(os.getenv("HEC_CONFIG", DEFAULT_CONFIG))
    if path.exists():
        parser.read(path, encoding="utf-8")
    return parser


_INI = _load_ini()


def _get(env: str, section: str, key: str, default: str = "") -> str:
    value = os.getenv(env)
    if value is not None:
        return value
    return _INI.get(section, key, fallback=default).strip()


def _secret(env: str, key: str) -> str:
    value = _get(env, "security", key)
    return "" if value == "change-me" else value


@dataclass
class DatabaseSettings:
    # PostgreSQL connection string, e.g. the Neon "app_api" string:
    # postgresql://app_api:<password>@<host>/neondb?sslmode=require&channel_binding=require
    url: str = field(default_factory=lambda: _get("HEC_DATABASE_URL", "database", "url").strip('"\''))

    @property
    def configured(self) -> bool:
        return self.url.startswith(("postgresql://", "postgres://"))


@dataclass
class Settings:
    database: DatabaseSettings = field(default_factory=DatabaseSettings)
    # "postgres" (default, uses [database] url) or "memory" (no database: demos and tests only, data is lost on restart).
    store: str = field(default_factory=lambda: os.getenv("HEC_STORE", "postgres"))
    # A random JWT secret is used if none is set, so tokens then do not survive a restart.
    jwt_secret: str = field(default_factory=lambda: _secret("HEC_JWT_SECRET", "jwt_secret") or secrets.token_hex(32))
    # Empty disables the internal job endpoints.
    internal_token: str = field(default_factory=lambda: _secret("HEC_INTERNAL_TOKEN", "internal_token"))
    access_token_ttl_s: int = 15 * 60
    refresh_token_ttl_days: int = 30
    r_service_url: str = field(default_factory=lambda: _get("HEC_R_SERVICE_URL", "r_service", "url",
                                                            "http://localhost:8001"))
    r_timeout_s: float = field(default_factory=lambda: float(
        _get("HEC_R_TIMEOUT_S", "r_service", "timeout_seconds", "1.5") or 1.5))
    terms_version: str = "2026-11"
    min_app_version: str = field(default_factory=lambda: _get("HEC_MIN_APP_VERSION", "app", "min_app_version",
                                                              "1.0.0"))
    login_required: bool = field(default_factory=lambda: _get("HEC_LOGIN_REQUIRED", "app", "login_required",
                                                              "true").lower() == "true")
    max_active_habits: int = 3
    dismiss_days: int = 14
    max_wg_members: int = 10
    wg_challenge_goal: int = 30
    grid_max_age_hours: int = 26
