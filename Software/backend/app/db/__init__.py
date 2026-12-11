"""MySQL / MariaDB support: connection settings, schema migrations and the catalogue seed.

    python -m app.db migrate     # apply pending migrations and seed the habit catalogue

Uses HEC_DATABASE_URL (or HEC_STORE when it is a mysql:// URL), for example
mysql://root@127.0.0.1:3306/hec for XAMPP's MariaDB.
"""

from __future__ import annotations

import json
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlparse

import pymysql

from .. import catalogue

MIGRATIONS_DIR = Path(__file__).parent / "migrations"
URL_SCHEMES = ("mysql://", "mariadb://")


def is_mysql_url(url: str) -> bool:
    return url.startswith(URL_SCHEMES)


def connect_args(url: str) -> dict:
    """mysql://user:password@host:port/database[?unix_socket=/path/mysql.sock] -> pymysql.connect() kwargs."""
    parts = urlparse(url)
    args = {
        "host": parts.hostname or "127.0.0.1",
        "port": parts.port or 3306,
        "user": unquote(parts.username or "root"),
        "password": unquote(parts.password or ""),
        "database": parts.path.lstrip("/"),
        "charset": "utf8mb4",
        "autocommit": True,
        "init_command": "SET time_zone = '+00:00'",  # DATETIME columns hold UTC
    }
    socket = parse_qs(parts.query).get("unix_socket")
    if socket:
        args["unix_socket"] = socket[0]
    return args


def connect(url: str):
    return pymysql.connect(**connect_args(url))


def _statements(sql: str) -> list[str]:
    """Split a migration file on semicolons at line end, dropping comment lines."""
    lines = [line for line in sql.splitlines() if not line.strip().startswith("--")]
    return [s.strip() for s in "\n".join(lines).split(";\n") if s.strip().rstrip(";").strip()]


def migrate(conn) -> list[str]:
    """Apply every migrations/NNN_*.sql file not applied yet, in order. Returns the applied names.

    MySQL commits DDL statements one by one, so a migration that fails half-way must be fixed by hand.
    """
    applied_now = []
    with conn.cursor() as cur:
        cur.execute("SELECT GET_LOCK('hec_migrate', 30)")  # one migrator at a time
        try:
            cur.execute("""CREATE TABLE IF NOT EXISTS schema_migrations (
                               name VARCHAR(255) NOT NULL PRIMARY KEY,
                               applied_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)) ENGINE = InnoDB""")
            cur.execute("SELECT name FROM schema_migrations")
            done = {row[0] if isinstance(row, (tuple, list)) else row["name"] for row in cur.fetchall()}
            for path in sorted(MIGRATIONS_DIR.glob("*.sql")):
                if path.name in done:
                    continue
                for statement in _statements(path.read_text(encoding="utf-8")):
                    cur.execute(statement.rstrip(";"))
                cur.execute("INSERT INTO schema_migrations (name) VALUES (%s)", (path.name,))
                applied_now.append(path.name)
            seed_habits(cur)
        finally:
            cur.execute("SELECT RELEASE_LOCK('hec_migrate')")
    conn.commit()
    return applied_now


def seed_habits(cur) -> None:
    """Upsert the catalogue from app/data/habits.json (the file stays the source of truth)."""
    version = catalogue.version()
    for h in catalogue.all_habits():
        cur.execute(
            """INSERT INTO habits (code, title, short_name, category, topic, effort, impact, metric, pairs_with,
                                   requires_appliance, checkins_per_week, r_habit_id, catalogue_version)
               VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
               ON DUPLICATE KEY UPDATE
                   title = VALUES(title), short_name = VALUES(short_name), category = VALUES(category),
                   topic = VALUES(topic), effort = VALUES(effort), impact = VALUES(impact), metric = VALUES(metric),
                   pairs_with = VALUES(pairs_with), requires_appliance = VALUES(requires_appliance),
                   checkins_per_week = VALUES(checkins_per_week), r_habit_id = VALUES(r_habit_id),
                   catalogue_version = VALUES(catalogue_version)""",
            (h["code"], h["title"], h["short_name"], h["category"], h["topic"], h["effort"], h["impact"],
             h["metric"], json.dumps(h["pairs_with"]), h["requires_appliance"], h["checkins_per_week"],
             h["r_habit_id"], version),
        )
