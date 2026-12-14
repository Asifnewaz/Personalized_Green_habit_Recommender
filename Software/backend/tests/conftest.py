from datetime import datetime, timedelta, timezone

import os

# Tests never read the developer's config.ini.
os.environ["HEC_CONFIG"] = os.devnull
os.environ.setdefault("HEC_STORE", "memory")  # app.main builds a default app at import time

import pytest  # noqa: E402
from fastapi.testclient import TestClient

from app.config import BERLIN, Settings
from app.main import create_app
from app.r_client import RServiceError
from app.repository import InMemoryRepository

# Tuesday 24 Nov 2026, 12:00 in Berlin (11:00 UTC)
NOW = datetime(2026, 11, 24, 12, 0, tzinfo=BERLIN)


class FakeR:
    """Stands in for r_service/plumber.R, returning payloads in the same shape."""

    def __init__(self):
        self.down = False
        self.calls = []

    def _check(self, name):
        self.calls.append(name)
        if self.down:
            raise RServiceError(f"{name}: down")

    def health(self):
        self._check("health")
        return {"status": "healthy"}

    def recommendations(self, profile):
        self._check("recommendations")
        self.last_profile = profile
        rows = [
            {"habit_id": "H04", "predicted_relevance": 0.81, "est_co2_kg_year": 120.0,
             "why_this": "High impact for your flat setup: ~120 kg CO2 per year (estimated)."},
            {"habit_id": "H05", "predicted_relevance": 0.78, "est_co2_kg_year": 150.0, "why_this": "unmapped"},
            {"habit_id": "H12", "predicted_relevance": 0.7, "est_co2_kg_year": 30.0, "why_this": "WG"},
            {"habit_id": "H01", "predicted_relevance": 0.6, "est_co2_kg_year": 13.0,
             "why_this": "Moving this to tomorrow's green window saves ~13 kg CO2 per year (estimated)."},
            {"habit_id": "H06", "predicted_relevance": 0.3, "est_co2_kg_year": 90.0, "why_this": "Air"},
        ]
        done = set(profile.get("completed_habits", [])) | set(profile.get("dismissed_habits", []))
        return {"model_source": "hand_set_weights_fallback", "count": 5, "forecast_source": "latest_forecast",
                "recommendations": [r for r in rows if r["habit_id"] not in done]}

    def green_hours(self):
        self._check("green_hours")
        start = datetime(2026, 11, 23, 23, 0, tzinfo=timezone.utc)  # 00:00 Berlin on 24 Nov
        hours = []
        for i in range(24):
            t = start + timedelta(hours=i)
            local_hour = i
            grams = 180 if 12 <= local_hour < 15 else 380
            hours.append({"datetime": t.strftime("%Y-%m-%dT%H:%M:%SZ"), "hour_of_day": local_hour,
                          "forecast_co2_g": grams, "green_window_id": 1 if 12 <= local_hour < 15 else None,
                          "window_grid_status": "green" if 12 <= local_hour < 15 else None})
        return {"status": "ok", "issue_time": "2026-11-23T17:05:00Z", "expiry": "2026-11-25T17:05:00Z",
                "is_stale": False, "hours": hours}

    def habit_trends(self, checkins):
        self._check("habit_trends")
        self.last_trends_input = checkins
        keys = {(c["user_id"], c["habit_id"]) for c in checkins}
        return [{"user_id": u, "habit_id": h, "status": "stable", "prompt_action": "fade",
                 "rolling_2wk_rate": 0.9, "weeks_tracked": 3} for u, h in keys]

    def run_nightly(self):
        self._check("run_nightly")
        return {"status": "success"}


class Clock:
    def __init__(self, now):
        self.now = now

    def __call__(self):
        return self.now


@pytest.fixture
def fake_r():
    return FakeR()


@pytest.fixture
def clock():
    return Clock(NOW)


# Set HEC_TEST_DB_NAME (plus HEC_TEST_DB_HOST/PORT/USER/PASSWORD/SOCKET) to run every test against a MySQL
# test database loaded from database_backup/hec_backup.sql. Its data is deleted before each test.
TEST_DB = None
if os.getenv("HEC_TEST_DB_NAME"):
    from app.config import DatabaseSettings

    TEST_DB = DatabaseSettings(
        host=os.getenv("HEC_TEST_DB_HOST", "127.0.0.1"), port=int(os.getenv("HEC_TEST_DB_PORT", "3306")),
        user=os.getenv("HEC_TEST_DB_USER", "root"), password=os.getenv("HEC_TEST_DB_PASSWORD", ""),
        name=os.environ["HEC_TEST_DB_NAME"], unix_socket=os.getenv("HEC_TEST_DB_SOCKET", ""))
DATA_TABLES = ["users", "wgs", "grid_days", "app_meta"]  # everything else cascades from these


@pytest.fixture(scope="session")
def db_repo():
    if not TEST_DB:
        pytest.skip("HEC_TEST_DB_NAME not set")
    from app.db.mysql import MySQLRepository

    repo = MySQLRepository(TEST_DB)
    yield repo
    repo.close()


def _clean(repo):
    for table in DATA_TABLES:  # DELETE (not TRUNCATE) so foreign keys cascade
        repo._exec(f"DELETE FROM {table}")
    repo._metrics.clear()


@pytest.fixture
def repo(request):
    if not TEST_DB:
        return InMemoryRepository()
    db = request.getfixturevalue("db_repo")
    _clean(db)
    return db


@pytest.fixture
def client(fake_r, clock, repo):
    settings = Settings(jwt_secret="test-secret-" + "x" * 32, internal_token="job-token")
    app = create_app(settings=settings, repo=repo, r=fake_r, clock=clock)
    return TestClient(app)


PROFILE = {
    "household_size": 3, "flat_size": "50_to_80", "postcode": "60311", "yearly_kwh": None,
    "hot_water": "central_boiler", "shower_duration": "5_to_10", "heating": "gas_central",
    "appliances": ["washer", "dishwasher", "oven"], "laundry_loads_per_week": 2, "dishwasher_runs_per_week": 3,
    "home_slots": [{"part": "midday", "days": "weekdays"}], "washer_has_delay_timer": False,
    "focus_areas": ["cutting_co2"], "nudge_frequency": "few_times_a_week", "shares_check_ins_anonymously": True,
}


def register(client, name="Lena", email="lena@example.com", invite_code=None):
    body = {"name": name, "email": email, "password": "secret123", "accepts_terms": True}
    if invite_code:
        body["invite_code"] = invite_code
    resp = client.post("/v1/auth/register", json=body)
    assert resp.status_code == 201, resp.text
    data = resp.json()
    return {"Authorization": f"Bearer {data['access_token']}"}, data


@pytest.fixture
def user(client):
    headers, _ = register(client)
    return headers


@pytest.fixture
def onboarded(client, user):
    resp = client.put("/v1/me/profile", json=PROFILE, headers=user)
    assert resp.status_code == 200, resp.text
    return user
