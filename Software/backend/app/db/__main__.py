"""python -m app.db migrate  - apply pending migrations and seed the habit catalogue."""

import sys

from ..config import Settings
from . import connect, is_mysql_url, migrate


def main(argv: list[str]) -> int:
    url = Settings().store
    if argv != ["migrate"] or not is_mysql_url(url):
        print(__doc__ + "\nSet HEC_DATABASE_URL=mysql://root@127.0.0.1:3306/hec first.")
        return 2
    conn = connect(url)
    try:
        applied = migrate(conn)
    finally:
        conn.close()
    print("Applied: " + (", ".join(applied) if applied else "nothing (schema is up to date)"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
