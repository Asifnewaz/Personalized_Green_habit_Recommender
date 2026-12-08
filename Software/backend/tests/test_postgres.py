"""PostgreSQL-specific checks. Run with HEC_TEST_DATABASE_URL set; skipped otherwise.

The whole API suite also runs against PostgreSQL when that variable is set.
"""

import psycopg
import pytest

from app import catalogue
from app.db import migrate
from tests.conftest import PROFILE, TEST_DB, _clean, register

pytestmark = pytest.mark.skipif(not TEST_DB, reason="HEC_TEST_DATABASE_URL not set")


def _count(table: str, where: str = "", params: tuple = ()) -> int:
    with psycopg.connect(TEST_DB) as conn:
        return conn.execute(f"SELECT count(*) FROM {table} {where}", params).fetchone()[0]


def test_migrations_are_idempotent_and_seed_catalogue(pg_repo):
    with psycopg.connect(TEST_DB) as conn:
        assert migrate(conn) == []  # already applied at startup
    assert _count("habits") == len(catalogue.all_habits())
    assert _count("schema_migrations") >= 1


def test_api_writes_rows_and_delete_cascades(client, repo):
    headers, data = register(client)
    uid = data["user"]["id"]
    client.put("/v1/me/profile", json=PROFILE, headers=headers)
    client.post("/v1/me/plan/habits/H01/start", headers=headers)
    client.put("/v1/me/habits/H01/check-ins/2026-11-24", json={}, headers=headers)
    client.post("/v1/wgs", json={"name": "Sonnenhof"}, headers=headers)

    assert _count("profiles", "WHERE user_id = %s", (uid,)) == 1
    assert _count("profiles", "WHERE user_id = %s AND postcode_region = '60'", (uid,)) == 1
    assert _count("recommendation_items", "WHERE user_id = %s", (uid,)) > 0
    assert _count("check_ins", "WHERE user_id = %s", (uid,)) == 1
    assert _count("wg_members", "WHERE user_id = %s", (uid,)) == 1

    assert client.delete("/v1/me", headers=headers).status_code == 204
    for table in ("users", "profiles", "settings", "consent_log", "recommendations", "recommendation_items",
                  "user_habits", "check_ins", "refresh_tokens", "wg_members"):
        assert _count(table, "WHERE user_id = %s" if table != "users" else "WHERE id = %s", (uid,)) == 0, table
    assert _count("wgs") == 0  # the last member left, so the WG was deleted


def test_email_is_unique_ignoring_case(pg_repo):
    _clean(pg_repo)
    base = {"name": "A", "password_hash": "x", "created_at": "2026-12-08T10:00:00+01:00",
            "terms_version": "2026-11", "consent_at": "2026-12-08T10:00:00+01:00"}
    pg_repo.add_user({**base, "id": "u_1", "email": "a@example.com"})
    with pytest.raises(psycopg.errors.UniqueViolation):
        pg_repo.add_user({**base, "id": "u_2", "email": "A@Example.com"})
