from app.r_client import parse_green_hours
from tests.conftest import FakeR


def test_health_ready_and_config(client, fake_r):
    assert client.get("/v1/health").json() == {"status": "ok"}
    resp = client.get("/v1/ready")
    assert resp.status_code == 503 and resp.json()["checks"]["grid_data_fresh"] is False
    client.post("/internal/jobs/grid", headers={"X-Internal-Token": "job-token"})
    assert client.get("/v1/ready").status_code == 200
    fake_r.down = True
    assert client.get("/v1/ready").json()["checks"]["r_service"] is False
    assert client.get("/v1/meta/app-config").json()["features"]["login_required"] is True


def test_green_software_reports_measured_metrics(client):
    client.get("/v1/habits")
    body = client.get("/v1/meta/green-software").json()
    assert body["metrics"][0]["unit"] == "ms" and body["changes"]


def test_missing_database_config_is_a_clear_error():
    import pytest

    from app.config import DatabaseSettings, Settings
    from app.repository import make_repository

    settings = Settings(database=DatabaseSettings(user="", name=""), store="mysql")
    with pytest.raises(RuntimeError, match="config.ini"):
        make_repository(settings)


def test_parse_green_hours_handles_plumber_column_format():
    body = FakeR().green_hours()
    rows = body["hours"]
    body["hours"] = {k: [r[k] for r in rows] for k in rows[0]}  # columns instead of rows
    day = parse_green_hours(body)[0]
    assert day["windows"] == [{"id": 1, "start_hour": 12, "end_hour": 15, "mean_grams_per_kwh": 180,
                               "grid_status": "green"}]
