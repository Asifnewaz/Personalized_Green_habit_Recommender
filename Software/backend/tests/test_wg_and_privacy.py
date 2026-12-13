from tests.conftest import PROFILE, register


def test_wg_flow_challenge_and_agreement(client):
    lena, _ = register(client)
    wg = client.post("/v1/wgs", json={"name": "Sonnenhof"}, headers=lena).json()
    code = wg["invite_code"]
    assert wg["members"][0]["avatar_color"] == "green_soft"

    jonas, data = register(client, "Jonas", "jonas@example.com", invite_code=code.lower())
    assert data["user"]["wg_id"] == wg["id"]
    mia, _ = register(client, "Mia", "mia@example.com")
    assert client.post("/v1/wgs/join", json={"invite_code": code}, headers=mia).status_code == 200

    # Mia does not share progress: her check-ins count in the total only.
    client.put("/v1/me/settings", json={"share_progress_with_wg": False}, headers=mia)
    for h in (lena, mia):
        client.put("/v1/me/profile", json=PROFILE, headers=h)
        client.post("/v1/me/plan/habits/H01/start", headers=h)
        client.put("/v1/me/habits/H01/check-ins/2026-11-24", json={}, headers=h)

    overview = client.get("/v1/wgs/current", headers=lena).json()
    assert [m["avatar_color"] for m in overview["members"]] == ["green_soft", "lime", "card"]
    ch = overview["challenge"]
    assert ch["habit_code"] == "H01" and ch["total"] == 2 and ch["days_left"] == 6
    assert len(ch["contributions"]) == 2  # Lena and Jonas, not Mia

    rules = {"rules": [{"text": "Laundry only in green hours", "habit_code": "H01"}]}
    client.put("/v1/wgs/current/agreement", json=rules, headers=lena)
    for h in (lena, jonas, mia):
        client.post("/v1/wgs/current/agreement/sign", headers=h)
    wins = client.get("/v1/me/quick-wins", headers=lena).json()
    assert next(i for i in wins["items"] if i["code"] == "H22")["done"] is True

    rotated = client.post("/v1/wgs/current/invite-code/rotate", headers=lena).json()
    assert rotated["invite_code"] != code
    assert client.post("/v1/wgs/current/leave", headers=mia).status_code == 204
    assert client.get("/v1/wgs/current", headers=mia).json()["code"] == "no_wg"


def test_export_and_delete(client, repo):
    lena, data = register(client)
    client.put("/v1/me/profile", json=PROFILE, headers=lena)
    client.post("/v1/wgs", json={"name": "Sonnenhof"}, headers=lena)
    export = client.get("/v1/me/export", headers=lena).json()
    assert "password_hash" not in export["account"] and export["profile"]["postcode_region"] == "60"
    assert [c["kind"] for c in export["consent_log"]] == ["terms", "improve_recommendations"]

    assert client.delete("/v1/me", headers=lena).status_code == 204
    assert client.get("/v1/me", headers=lena).status_code == 401
    assert client.post("/v1/auth/refresh", json={"refresh_token": data["refresh_token"]}).status_code == 401
    assert repo.get_profile(data["user"]["id"]) is None and repo.get_membership(data["user"]["id"]) is None
