from app.r_client import parse_green_hours
from app.repository import JsonFileRepository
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


def test_json_file_store_survives_restart(tmp_path):
    path = tmp_path / "store.json"
    repo = JsonFileRepository(str(path))
    repo.add_user({"id": "u_1", "name": "Lena", "email": "lena@example.com"})
    repo.upsert_check_in({"user_id": "u_1", "code": "H01", "date": "2026-11-24", "state": "done"})
    reopened = JsonFileRepository(str(path))
    assert reopened.get_user_by_email("LENA@example.com")["id"] == "u_1"
    assert len(reopened.list_check_ins(["u_1"])) == 1


def test_parse_green_hours_handles_plumber_column_format():
    body = FakeR().green_hours()
    rows = body["hours"]
    body["hours"] = {k: [r[k] for r in rows] for k in rows[0]}  # columns instead of rows
    day = parse_green_hours(body)[0]
    assert day["windows"] == [{"id": 1, "start_hour": 12, "end_hour": 15, "mean_grams_per_kwh": 180,
                               "grid_status": "green"}]
