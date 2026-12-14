"""python -m app.db check  - connect with the [database] settings in config.ini and check the schema."""

import sys

from ..config import Settings
from . import EXPECTED_TABLES, connect


def main(argv: list[str]) -> int:
    db = Settings().database
    if argv != ["check"]:
        print(__doc__)
        return 2
    if not db.configured:
        print("Fill in [database] user and name in config.ini (copy config.example.ini) first.")
        return 2
    conn = connect(db)
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT table_name FROM information_schema.tables WHERE table_schema = %s", (db.name,))
            tables = {row[0] for row in cur.fetchall()}
            missing = sorted(EXPECTED_TABLES - tables)
            habits = 0
            if "habits" in tables:
                cur.execute("SELECT COUNT(*) FROM habits")
                habits = cur.fetchone()[0]
    finally:
        conn.close()
    print(f"Connected to {db.name} on {db.unix_socket or f'{db.host}:{db.port}'} as {db.user}.")
    if missing:
        print("Missing tables: " + ", ".join(missing) + ". Import database_backup/hec_backup.sql.")
        return 1
    print(f"All {len(EXPECTED_TABLES)} tables found, {habits} habits in the catalogue.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
