from tests.conftest import register


def test_register_login_refresh_logout(client):
    _, data = register(client)
    assert data["user"]["has_profile"] is False and data["expires_in"] == 900

    resp = client.post("/v1/auth/login", json={"email": "LENA@example.com", "password": "secret123"})
    assert resp.status_code == 200
    refresh = resp.json()["refresh_token"]

    rotated = client.post("/v1/auth/refresh", json={"refresh_token": refresh})
    assert rotated.status_code == 200
    # The old refresh token is revoked after rotation.
    assert client.post("/v1/auth/refresh", json={"refresh_token": refresh}).status_code == 401

    new_refresh = rotated.json()["refresh_token"]
    assert client.post("/v1/auth/logout", json={"refresh_token": new_refresh}).status_code == 204
    assert client.post("/v1/auth/refresh", json={"refresh_token": new_refresh}).status_code == 401


def test_register_validation_uses_problem_json(client):
    resp = client.post("/v1/auth/register", json={"name": "L", "email": "a@b.de", "password": "short",
                                                  "accepts_terms": True})
    assert resp.status_code == 422
    assert resp.headers["content-type"].startswith("application/problem+json")
    body = resp.json()
    assert body["code"] == "password_too_short"
    assert body["errors"] == [{"field": "password", "code": "password_too_short"}]


def test_duplicate_email_and_bad_invite(client):
    register(client)
    dup = client.post("/v1/auth/register", json={"name": "X", "email": "Lena@Example.com", "password": "secret123",
                                                 "accepts_terms": True})
    assert dup.status_code == 409 and dup.json()["code"] == "email_taken"

    bad = client.post("/v1/auth/register", json={"name": "Mia", "email": "mia@example.com", "password": "secret123",
                                                 "accepts_terms": True, "invite_code": "nope-11"})
    assert bad.status_code == 422 and bad.json()["code"] == "invalid_invite_code"
    # No account was created, so the same email can register after fixing the code.
    assert client.post("/v1/auth/login", json={"email": "mia@example.com", "password": "secret123"}).status_code == 401


def test_login_rate_limit(client):
    register(client)
    for _ in range(5):
        assert client.post("/v1/auth/login", json={"email": "lena@example.com", "password": "wrongpass"}).status_code == 401
    resp = client.post("/v1/auth/login", json={"email": "lena@example.com", "password": "secret123"})
    assert resp.status_code == 429 and "retry-after" in resp.headers


def test_requires_token(client):
    assert client.get("/v1/me").status_code == 401
    assert client.get("/v1/me", headers={"Authorization": "Bearer junk"}).status_code == 401
