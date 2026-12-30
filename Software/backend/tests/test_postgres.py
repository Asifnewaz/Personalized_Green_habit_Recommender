"""PostgreSQL checks. Run with HEC_TEST_DATABASE_URL set (see conftest.py); skipped otherwise.

The whole API suite also runs against PostgreSQL when that variable is set.
"""

import psycopg
import pytest

from app import catalogue
from app.db import EXPECTED_TABLES, connect, existing_tables
from tests.conftest import PROFILE, TEST_DB, _clean, register

pytestmark = pytest.mark.skipif(not TEST_DB, reason="HEC_TEST_DATABASE_URL not set")


def _count(table: str, where: str = "", params: tuple = ()) -> int:
    with connect(TEST_DB.url) as conn:
        return conn.execute(f"SELECT count(*) FROM {table} {where}", params).fetchone()[0]


def test_schema_has_every_table_and_the_catalogue(db_repo):
    with connect(TEST_DB.url) as conn:
        assert EXPECTED_TABLES <= existing_tables(conn)
    assert _count("habits") == len(catalogue.all_habits())


def test_api_writes_rows_and_delete_cascades(client, repo):
    headers, data = register(client)
    uid = data["user"]["id"]
    client.put("/v1/me/profile", json=PROFILE, headers=headers)
    client.post("/v1/me/plan/habits/H01/start", headers=headers)
    client.put("/v1/me/habits/H01/check-ins/2026-11-24", json={}, headers=headers)
    client.put("/v1/me/quick-wins/H17", json={"done": True}, headers=headers)
    client.post("/v1/wgs", json={"name": "Sonnenhof"}, headers=headers)

    assert _count("profiles", "WHERE user_id = %s AND postcode_region = '60'", (uid,)) == 1
    assert _count("profiles", "WHERE user_id = %s AND answers ? 'postcode'", (uid,)) == 0  # never stored
    assert _count("habit_rankings", "WHERE user_id = %s", (uid,)) > 0
    assert _count("check_ins", "WHERE user_id = %s AND co2_saved_kg IS NOT NULL", (uid,)) == 1
    assert _count("quick_wins", "WHERE user_id = %s", (uid,)) == 1
    assert _count("consent_log", "WHERE user_id = %s", (uid,)) >= 1
    assert _count("wg_members", "WHERE user_id = %s", (uid,)) == 1
    assert _count("wg_agreements") == 1

    assert client.delete("/v1/me", headers=headers).status_code == 204
    for table in ("profiles", "settings", "consent_log", "habit_rankings", "user_habits", "check_ins",
                  "quick_wins", "refresh_tokens", "wg_members", "habit_adherence"):
        assert _count(table, "WHERE user_id = %s", (uid,)) == 0, table
    assert _count("users", "WHERE id = %s", (uid,)) == 0
    assert _count("wgs") == 0  # the last member left, so the WG was deleted (agreement cascades)
    assert _count("wg_agreements") == 0


def test_email_is_unique_ignoring_case(db_repo):
    _clean(db_repo)
    base = {"name": "A", "password_hash": "x", "created_at": "2026-12-08T10:00:00+01:00",
            "terms_version": "2026-11", "consent_at": "2026-12-08T10:00:00+01:00"}
    db_repo.add_user({**base, "id": "00000000-0000-4000-8000-000000000001", "email": "a@example.com"})
    assert db_repo.get_user_by_email("A@Example.COM")["id"] == "00000000-0000-4000-8000-000000000001"
    with pytest.raises(psycopg.errors.UniqueViolation):
        db_repo.add_user({**base, "id": "00000000-0000-4000-8000-000000000002", "email": "A@Example.com"})


def test_ids_that_are_not_uuids_are_not_found(db_repo):
    _clean(db_repo)
    assert db_repo.get_user("u_1234") is None  # e.g. a token from before the switch to PostgreSQL
    assert db_repo.get_wg("not-a-uuid") is None
    assert db_repo.list_check_ins(["x"]) == []


def test_check_constraints_are_enforced(db_repo):
    _clean(db_repo)
    with pytest.raises(psycopg.errors.CheckViolation):
        db_repo._exec("INSERT INTO grid_intensity (date, hour, grams_per_kwh, kind) VALUES ('2026-12-01', 24, 1, 'forecast')")


def test_metrics_are_written_in_batches_and_survive_a_restart(client, repo):
    client.get("/v1/habits")
    client.get("/v1/meta/app-config")
    assert _count("api_metrics") == 0  # buffered, not one INSERT per request
    report = client.get("/v1/meta/green-software").json()  # reading flushes the buffer
    assert _count("api_metrics") >= 2
    assert {m["title"] for m in report["metrics"]} >= {"CPU per request", "Response size"}


def test_grid_day_round_trip_keeps_actuals(db_repo):
    _clean(db_repo)
    hours = [380] * 24
    db_repo.save_grid_day({"date": "2026-11-24", "kind": "forecast", "source": "SMARD", "is_stale": False,
                           "generated_at": "2026-11-23T18:05:00+01:00", "grams_per_kwh": hours,
                           "windows": [{"id": 1, "start_hour": 12, "end_hour": 15, "mean_grams_per_kwh": 180,
                                        "grid_status": "green"}]})
    db_repo._exec("INSERT INTO grid_intensity (date, hour, grams_per_kwh, kind) VALUES ('2026-11-24', 0, 300, 'actual')")
    day = db_repo.get_grid_day("2026-11-24")
    assert day["kind"] == "mixed" and day["grams_per_kwh"][0] == 300 and day["grams_per_kwh"][1] == 380
    assert day["windows"][0]["start_hour"] == 12
    # A new forecast snapshot replaces the forecast rows only.
    db_repo.save_grid_day({**day, "kind": "forecast", "grams_per_kwh": [200] * 24})
    assert db_repo.get_grid_day("2026-11-24")["grams_per_kwh"][:2] == [300, 200]
