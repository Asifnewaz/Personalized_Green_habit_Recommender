"""PostgreSQL (Neon) connection, schema setup and catalogue seed.

The schema lives in db/migrations/ (001_init.sql, 002_backend_additions.sql,
003_grants.sql). The API connects as the app_api role, which can read and
write data but cannot create tables, so the migrations run once as the owner
role. See DATABASE.md, or run:

    python -m app.db check                     # as app_api, with [database] url in config.ini
    python -m app.db setup "<owner url>"       # once, as neondb_owner: migrations + grants
    python -m app.db seed                      # habit catalogue from app/data/habits.json
"""

from __future__ import annotations

from pathlib import Path

import psycopg
from psycopg.types.json import Jsonb

from .. import catalogue

MIGRATIONS_DIR = Path(__file__).resolve().parents[2] / "db" / "migrations"

# Tables the API expects after 001 + 002.
EXPECTED_TABLES = {
    # 001_init.sql
    "users", "refresh_tokens", "login_attempts", "settings", "profiles", "habits", "user_habits", "check_ins",
    "quick_wins", "wgs", "wg_members", "wg_agreements", "wg_agreement_signatures", "wg_challenges",
    "grid_intensity", "habit_rankings", "user_impact", "api_metrics",
    # 002_backend_additions.sql
    "consent_log", "green_windows", "habit_adherence", "app_meta",
}

# Each migration and a table that only exists once it has run (003 is re-runnable).
MIGRATIONS = [
    ("001_init.sql", "users"),
    ("002_backend_additions.sql", "consent_log"),
    ("003_grants.sql", None),
]

# Neon's pooled endpoint runs PgBouncer in transaction mode, so the driver must not
# keep server-side prepared statements between transactions.
CONNECT_KWARGS = {"prepare_threshold": None, "connect_timeout": 10}


def connect(url: str, **kwargs) -> psycopg.Connection:
    return psycopg.connect(url, **{**CONNECT_KWARGS, **kwargs})


def existing_tables(conn: psycopg.Connection) -> set[str]:
    rows = conn.execute(
        "SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'").fetchall()
    return {r[0] for r in rows}


def migrate(owner_url: str, log=print) -> None:
    """Run the migrations that have not run yet. Needs the owner role (it creates tables)."""
    with connect(owner_url, autocommit=True) as conn:
        for filename, marker in MIGRATIONS:
            if marker and marker in existing_tables(conn):
                log(f"  {filename}: already applied")
                continue
            conn.execute((MIGRATIONS_DIR / filename).read_text(encoding="utf-8"))
            log(f"  {filename}: applied")


def seed_habits(conn: psycopg.Connection) -> int:
    """Insert or update the habit catalogue from app/data/habits.json. Returns the number of habits."""
    habits = catalogue.all_habits()
    with conn.transaction():
        for h in habits:
            conn.execute(
                """INSERT INTO habits (code, title, category, topic, effort, impact, is_quick_win, active)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, true)
                   ON CONFLICT (code) DO UPDATE SET title = EXCLUDED.title, category = EXCLUDED.category,
                       topic = EXCLUDED.topic, effort = EXCLUDED.effort, impact = EXCLUDED.impact,
                       is_quick_win = EXCLUDED.is_quick_win, active = true""",
                (h["code"], h["title"], h["category"], h["topic"], h["effort"], h["impact"],
                 h["category"] == "one_time"))
    return len(habits)


__all__ = ["CONNECT_KWARGS", "EXPECTED_TABLES", "Jsonb", "connect", "existing_tables", "migrate", "seed_habits"]
