"""python -m app.db migrate  - apply pending migrations and seed the habit catalogue."""

import sys

import psycopg

from ..config import Settings
from . import migrate


def main(argv: list[str]) -> int:
    dsn = Settings().store
    if argv != ["migrate"] or not dsn.startswith(("postgresql://", "postgres://")):
        print(__doc__ + "\nSet HEC_DATABASE_URL=postgresql://user@localhost:5432/hec first.")
        return 2
    with psycopg.connect(dsn) as conn:
        applied = migrate(conn)
    print("Applied: " + (", ".join(applied) if applied else "nothing (schema is up to date)"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
