"""MySQL / MariaDB checks. Run with HEC_TEST_DB_NAME set (see conftest.py); skipped otherwise.

The whole API suite also runs against MySQL when that variable is set.
"""

import pymysql
import pytest

from app import catalogue
from app.db import EXPECTED_TABLES, connect
from tests.conftest import PROFILE, TEST_DB, _clean, register

pytestmark = pytest.mark.skipif(not TEST_DB, reason="HEC_TEST_DB_NAME not set")


def _count(table: str, where: str = "", params: tuple = ()) -> int:
    conn = connect(TEST_DB)
    try:
        with conn.cursor() as cur:
            cur.execute(f"SELECT COUNT(*) FROM {table} {where}", params)
            return cur.fetchone()[0]
    finally:
        conn.close()


def test_schema_matches_backup(db_repo):
    conn = connect(TEST_DB)
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT table_name FROM information_schema.tables WHERE table_schema = %s", (TEST_DB.name,))
            tables = {r[0] for r in cur.fetchall()}
    finally:
        conn.close()
    assert EXPECTED_TABLES <= tables
    assert _count("habits") == len(catalogue.all_habits())


def test_api_writes_rows_and_delete_cascades(client, repo):
    headers, data = register(client)
    uid = data["user"]["id"]
    client.put("/v1/me/profile", json=PROFILE, headers=headers)
    client.post("/v1/me/plan/habits/H01/start", headers=headers)
    client.put("/v1/me/habits/H01/check-ins/2026-11-24", json={}, headers=headers)
    client.post("/v1/wgs", json={"name": "Sonnenhof"}, headers=headers)

    assert _count("profiles", "WHERE user_id = %s AND postcode_region = '60'", (uid,)) == 1
    assert _count("recommendation_items", "WHERE user_id = %s", (uid,)) > 0
    assert _count("check_ins", "WHERE user_id = %s", (uid,)) == 1
    assert _count("wg_members", "WHERE user_id = %s", (uid,)) == 1

    assert client.delete("/v1/me", headers=headers).status_code == 204
    for table in ("profiles", "settings", "consent_log", "recommendations", "recommendation_items",
                  "user_habits", "check_ins", "refresh_tokens", "wg_members"):
        assert _count(table, "WHERE user_id = %s", (uid,)) == 0, table
    assert _count("users", "WHERE id = %s", (uid,)) == 0
    assert _count("wgs") == 0  # the last member left, so the WG was deleted


def test_email_is_unique_ignoring_case(db_repo):
    _clean(db_repo)
    base = {"name": "A", "password_hash": "x", "created_at": "2026-12-08T10:00:00+01:00",
            "terms_version": "2026-11", "consent_at": "2026-12-08T10:00:00+01:00"}
    db_repo.add_user({**base, "id": "u_1", "email": "a@example.com"})
    with pytest.raises(pymysql.err.IntegrityError):
        db_repo._exec("INSERT INTO users (id, name, email, password_hash, created_at, terms_version, consent_at) "
                      "VALUES ('u_2', 'B', 'A@Example.com', 'x', NOW(), '2026-11', NOW())")


def test_check_constraints_are_enforced(db_repo):
    _clean(db_repo)
    with pytest.raises(pymysql.err.OperationalError):  # MariaDB reports CHECK failures as error 4025
        db_repo._exec("INSERT INTO grid_days (date, kind, source) VALUES ('2026-12-01', 'guess', 'x')")
