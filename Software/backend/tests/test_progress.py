from datetime import datetime, timedelta

from app.config import BERLIN

JOB = {"X-Internal-Token": "job-token"}


def _start(client, headers, code):
    assert client.post(f"/v1/me/plan/habits/{code}/start", headers=headers).status_code == 200


def test_grid_needs_job_then_serves_r_forecast(client):
    resp = client.get("/v1/grid/intensity?date=2026-11-24")
    assert resp.status_code == 503 and resp.headers["retry-after"]
    assert client.post("/internal/jobs/grid").status_code == 403
    assert client.post("/internal/jobs/grid", headers=JOB).json()["days"] == ["2026-11-24"]
    body = client.get("/v1/grid/intensity?date=2026-11-24").json()
    assert len(body["grams_per_kwh"]) == 24 and body["grams_per_kwh"][12] == 180 and body["grams_per_kwh"][0] == 380


def test_check_in_states_and_rules(client, onboarded):
    client.post("/internal/jobs/grid", headers=JOB)
    url = "/v1/me/habits/H01/check-ins/2026-11-24"
    resp = client.put(url, json={"occurred_at": "2026-11-24T12:20:00+01:00"}, headers=onboarded)
    assert resp.status_code == 409 and resp.json()["code"] == "habit_not_active"

    _start(client, onboarded, "H01")
    body = client.put(url, json={"occurred_at": "2026-11-24T12:20:00+01:00"}, headers=onboarded).json()
    assert body == {"state": "done", "co2_saved_kg": 0.25, "streak": 1}
    # Idempotent PUT: the same day again overwrites, here outside the green window.
    body = client.put(url, json={"occurred_at": "2026-11-24T19:00:00+01:00"}, headers=onboarded).json()
    assert body["state"] == "partial" and body["co2_saved_kg"] is None

    old = client.put("/v1/me/habits/H01/check-ins/2026-11-21", json={}, headers=onboarded)
    assert old.status_code == 422 and old.json()["code"] == "check_in_out_of_range"

    detail = client.get("/v1/me/habits/H01", headers=onboarded).json()
    assert detail["status"] == "active" and detail["day"] == 1
    assert detail["check_ins"]["week_starts"][-1] == "2026-11-23"
    assert detail["check_ins"]["grid"][-1] == ["none", "partial", "none", "none", "none", "none", "none"]

    assert client.delete(url, headers=onboarded).status_code == 204
    assert client.delete(url, headers=onboarded).status_code == 404


def test_dashboard_green_hours_and_impact(client, onboarded):
    client.post("/internal/jobs/grid", headers=JOB)
    _start(client, onboarded, "H01")
    client.put("/v1/me/habits/H01/check-ins/2026-11-24", json={"occurred_at": "2026-11-24T12:20:00+01:00"},
               headers=onboarded)

    dash = client.get("/v1/me/dashboard", headers=onboarded).json()
    assert dash["user_name"] == "Lena" and dash["wg_name"] is None
    assert dash["daily_kg"] == [0.0, 0.25, None, None, None, None, None]
    assert dash["weekly_change_kg"] == -0.25
    assert dash["green_window"]["ends_at"] == "15:00" and dash["green_window"]["habit_code"] == "H01"
    assert dash["habit_in_progress"]["code"] == "H01"
    assert dash["next_habit"]["code"] == "H05"

    green = client.get("/v1/me/green-hours?date=2026-11-24", headers=onboarded).json()
    assert green["window"] == {"start_hour": 12, "end_hour": 15, "mean_grams_per_kwh": 180}
    assert green["suggestions"][0]["code"] == "H01"

    impact = client.get("/v1/me/impact", headers=onboarded).json()
    assert impact["co2_saved_kg"] == round(0.25, 1)
    assert impact["habits_in_progress"] == 1 and impact["quick_wins"]["total"] == 6


def test_nightly_job_scores_adherence_in_r(client, onboarded, clock, fake_r):
    _start(client, onboarded, "H05")
    # Check in on a few days, then move the clock two weeks ahead so full weeks exist.
    for d in ("2026-11-24", "2026-11-23"):
        client.put(f"/v1/me/habits/H05/check-ins/{d}", json={}, headers=onboarded)
    clock.now = datetime(2026, 12, 8, 3, 0, tzinfo=BERLIN)
    report = client.post("/internal/jobs/nightly", headers=JOB).json()
    assert report["adherence_scored"] == 1 and report["recommendations_refreshed"] == 1
    rows = fake_r.last_trends_input
    assert rows[0] == {"user_id": rows[0]["user_id"], "habit_id": "H05", "week_start": "2026-11-23",
                       "due_opportunities": 7, "completed_opportunities": 2}
    plan = client.get("/v1/me/plan", headers=onboarded).json()
    assert plan["statuses"]["H05"] == "automatic"
    detail = client.get("/v1/me/habits/H05", headers=onboarded).json()
    assert detail["automaticity"] == 0.9 and detail["reminder_stages"][1]["is_current"] is True


def test_quick_wins(client, onboarded):
    body = client.put("/v1/me/quick-wins/H17", json={"done": True}, headers=onboarded).json()
    led = next(i for i in body["items"] if i["code"] == "H17")
    assert led["done"] and led["done_at"] == "2026-11-24" and led["done_week"] == 1 and body["done_count"] == 1
    resp = client.put("/v1/me/quick-wins/H22", json={"done": True}, headers=onboarded)
    assert resp.status_code == 409 and resp.json()["code"] == "managed_by_wg"
    assert client.put("/v1/me/quick-wins/H01", json={"done": True}, headers=onboarded).status_code == 404
