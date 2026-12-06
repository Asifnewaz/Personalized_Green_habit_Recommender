from tests.conftest import PROFILE


def test_profile_calls_r_and_maps_codes(client, user, fake_r, repo):
    resp = client.put("/v1/me/profile", json=PROFILE, headers=user)
    assert resp.status_code == 200
    body = resp.json()
    assert body["fallback"] is False
    codes = [h["code"] for h in body["first_habits"]]
    # R H04 -> API H05, R H01 -> H01, R H06 -> H07; R H05 has no API code; R H12 (one-time) is a quick win.
    assert codes == ["H05", "H01", "H07"]
    assert body["first_habits"][0]["reason"]["reason_code"] == "r_recommender"
    assert body["first_habits"][0]["savings"] == {"co2_kg_per_month": 10.0}

    sent = fake_r.last_profile
    assert sent["has_washing_machine"] and sent["has_dishwasher"] and sent["heating_type"] == "gas"

    stored = client.get("/v1/me/profile", headers=user).json()
    assert stored["postcode_region"] == "60" and "postcode" not in stored
    assert client.get("/v1/me/settings", headers=user).json()["improve_recommendations"] is True


def test_profile_falls_back_when_r_is_down(client, user, fake_r):
    fake_r.down = True
    body = client.put("/v1/me/profile", json=PROFILE, headers=user).json()
    assert body["fallback"] is True
    assert body["first_habits"][0]["code"] == "H05"


def test_profile_validation(client, user):
    bad = dict(PROFILE, household_size=9)
    resp = client.put("/v1/me/profile", json=bad, headers=user)
    assert resp.status_code == 422 and resp.json()["code"] == "household_size_out_of_range"


def test_home_slots_dropped_without_consent(client, user):
    client.put("/v1/me/profile", json=dict(PROFILE, shares_check_ins_anonymously=False), headers=user)
    assert client.get("/v1/me/profile", headers=user).json()["home_slots"] is None


def test_plan_start_dismiss_and_limit(client, onboarded):
    plan = client.get("/v1/me/plan", headers=onboarded).json()
    assert plan["next"]["code"] == "H05" and plan["statuses"] == {"H05": "next"}

    plan = client.post("/v1/me/plan/habits/H05/start", headers=onboarded).json()
    assert plan["statuses"]["H05"] == "active" and plan["next"]["code"] == "H01"
    # Idempotent
    assert client.post("/v1/me/plan/habits/H05/start", headers=onboarded).status_code == 200

    plan = client.post("/v1/me/plan/habits/H01/dismiss", headers=onboarded).json()
    assert plan["statuses"]["H01"] == "dismissed" and plan["next"]["code"] == "H07"
    assert any(r["reason_code"] == "pairs_with" for r in plan["next"]["reasons"])

    for code in ("H07", "H09"):
        assert client.post(f"/v1/me/plan/habits/{code}/start", headers=onboarded).status_code == 200
    resp = client.post("/v1/me/plan/habits/H14/start", headers=onboarded)
    assert resp.status_code == 409 and resp.json()["code"] == "too_many_active_habits"


def test_catalogue_is_public_and_cached(client):
    resp = client.get("/v1/habits")
    assert resp.status_code == 200 and "max-age=86400" in resp.headers["cache-control"]
    etag = resp.headers["etag"]
    assert client.get("/v1/habits", headers={"If-None-Match": etag}).status_code == 304
    assert client.get("/v1/habits/H99").status_code == 404
