"""Database commands.

    python -m app.db check               connect as app_api ([database] url in config.ini) and check the schema
    python -m app.db setup "<owner url>" once, as neondb_owner: run the migrations and grants, then seed habits
    python -m app.db seed                insert or update the habit catalogue (as app_api)
"""

import sys

import psycopg

from ..config import Settings
from . import EXPECTED_TABLES, connect, existing_tables, migrate, seed_habits


def _redact(url: str) -> str:
    """postgresql://user:secret@host/db -> postgresql://user:***@host/db"""
    head, sep, tail = url.partition("@")
    if not sep or ":" not in head.split("//", 1)[-1]:
        return url
    scheme_user, _, _ = head.rpartition(":")
    return f"{scheme_user}:***@{tail}"


def check(url: str) -> int:
    with connect(url) as conn:
        user, version = conn.execute("SELECT current_user, current_setting('server_version')").fetchone()
        tables = existing_tables(conn)
        missing = sorted(EXPECTED_TABLES - tables)
        habits = conn.execute("SELECT count(*) FROM habits").fetchone()[0] if "habits" in tables else 0
    print(f"Connected to {_redact(url)} as {user} (PostgreSQL {version}).")
    if missing:
        print("Missing tables: " + ", ".join(missing))
        print('Run once as the owner role:  python -m app.db setup "<neondb_owner connection string>"')
        return 1
    print(f"All {len(EXPECTED_TABLES)} tables found, {habits} habits in the catalogue.")
    if habits == 0:
        print("The habit catalogue is empty. Run:  python -m app.db seed")
        return 1
    return 0


def main(argv: list[str]) -> int:
    if not argv or argv[0] not in ("check", "setup", "seed"):
        print(__doc__)
        return 2
    url = Settings().database.url
    if argv[0] == "setup":
        if len(argv) != 2:
            print('Usage: python -m app.db setup "<neondb_owner connection string>"')
            return 2
        print("Running migrations as the owner role:")
        migrate(argv[1])
        with connect(argv[1]) as conn:
            print(f"Seeded {seed_habits(conn)} habits.")
        return 0
    if not url:
        print("Set [database] url in config.ini (copy config.example.ini) or HEC_DATABASE_URL first.")
        return 2
    try:
        if argv[0] == "seed":
            with connect(url) as conn:
                print(f"Seeded {seed_habits(conn)} habits.")
            return 0
        return check(url)
    except psycopg.OperationalError as exc:
        print(f"Could not connect to {_redact(url)}: {exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
