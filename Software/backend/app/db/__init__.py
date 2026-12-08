"""PostgreSQL support: schema migrations and the catalogue seed.

    python -m app.db migrate     # apply pending migrations and seed the habit catalogue

Uses HEC_DATABASE_URL (or HEC_STORE when it is a postgresql:// URL).
"""

from __future__ import annotations

from pathlib import Path

from psycopg.rows import tuple_row

from .. import catalogue

MIGRATIONS_DIR = Path(__file__).parent / "migrations"


def migrate(conn) -> list[str]:
    """Apply every migrations/NNN_*.sql file not applied yet, in order. Returns the applied names."""
    applied_now = []
    with conn.transaction():
        conn.execute("SELECT pg_advisory_xact_lock(724001)")  # one migrator at a time
        conn.execute("""CREATE TABLE IF NOT EXISTS schema_migrations (
                            name text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())""")
        cur = conn.cursor(row_factory=tuple_row)  # works whatever row factory the connection uses
        done = {r[0] for r in cur.execute("SELECT name FROM schema_migrations").fetchall()}
        for path in sorted(MIGRATIONS_DIR.glob("*.sql")):
            if path.name in done:
                continue
            conn.execute(path.read_text(encoding="utf-8"))
            conn.execute("INSERT INTO schema_migrations (name) VALUES (%s)", (path.name,))
            applied_now.append(path.name)
        seed_habits(conn)
    return applied_now


def seed_habits(conn) -> None:
    """Upsert the catalogue from app/data/habits.json (the file stays the source of truth)."""
    version = catalogue.version()
    for h in catalogue.all_habits():
        conn.execute(
            """INSERT INTO habits (code, title, short_name, category, topic, effort, impact, metric, pairs_with,
                                   requires_appliance, checkins_per_week, r_habit_id, catalogue_version)
               VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
               ON CONFLICT (code) DO UPDATE SET
                   title = EXCLUDED.title, short_name = EXCLUDED.short_name, category = EXCLUDED.category,
                   topic = EXCLUDED.topic, effort = EXCLUDED.effort, impact = EXCLUDED.impact,
                   metric = EXCLUDED.metric, pairs_with = EXCLUDED.pairs_with,
                   requires_appliance = EXCLUDED.requires_appliance,
                   checkins_per_week = EXCLUDED.checkins_per_week, r_habit_id = EXCLUDED.r_habit_id,
                   catalogue_version = EXCLUDED.catalogue_version""",
            (h["code"], h["title"], h["short_name"], h["category"], h["topic"], h["effort"], h["impact"],
             h["metric"], h["pairs_with"], h["requires_appliance"], h["checkins_per_week"], h["r_habit_id"],
             version),
        )
