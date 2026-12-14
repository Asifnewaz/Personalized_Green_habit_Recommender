"""MySQL / MariaDB connection settings.

The schema is not created by the API. Load it once from
database_backup/hec_backup.sql (see DATABASE.md), then put the credentials in
config.ini. Check the connection with:

    python -m app.db check
"""

from __future__ import annotations

import pymysql

from ..config import DatabaseSettings

# Tables the API expects (database_backup/hec_backup.sql).
EXPECTED_TABLES = {
    "habits", "users", "refresh_tokens", "settings", "consent_log", "profiles", "recommendations",
    "recommendation_items", "user_habits", "check_ins", "quick_wins", "adherence", "wgs", "wg_members",
    "wg_agreement_rules", "wg_agreement_signatures", "wg_challenges", "grid_days", "grid_hours",
    "green_windows", "app_meta",
}


def connect_args(db: DatabaseSettings) -> dict:
    args = {
        "host": db.host,
        "port": db.port,
        "user": db.user,
        "password": db.password,
        "database": db.name,
        "charset": "utf8mb4",
        "autocommit": True,
        "init_command": "SET time_zone = '+00:00'",  # DATETIME columns hold UTC
    }
    if db.unix_socket:
        args["unix_socket"] = db.unix_socket
    return args


def connect(db: DatabaseSettings):
    return pymysql.connect(**connect_args(db))
