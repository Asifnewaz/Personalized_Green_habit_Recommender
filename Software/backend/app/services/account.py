"""Accounts, tokens, settings, GDPR export and deletion."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone

from ..deps import Context
from ..errors import Problem
from ..security import (hash_password, make_access_token, new_id, new_refresh_token, token_hash,
                        verify_password)
from . import wg as wg_service

LOGIN_WINDOW = timedelta(minutes=15)
MAX_FAILED_LOGINS = 5


def _issue_tokens(ctx: Context, user: dict) -> dict:
    refresh = new_refresh_token()
    expires = datetime.now(timezone.utc) + timedelta(days=ctx.settings.refresh_token_ttl_days)
    ctx.repo.add_refresh_token(token_hash(refresh), {"user_id": user["id"], "expires_at": expires.isoformat(),
                                                     "revoked": False})
    membership = ctx.repo.get_membership(user["id"])
    return {
        "access_token": make_access_token(user["id"], ctx.settings.jwt_secret, ctx.settings.access_token_ttl_s),
        "refresh_token": refresh,
        "expires_in": ctx.settings.access_token_ttl_s,
        "user": {"id": user["id"], "name": user["name"],
                 "has_profile": ctx.repo.get_profile(user["id"]) is not None,
                 "wg_id": membership["wg_id"] if membership else None},
    }


def register(ctx: Context, name: str, email: str, password: str, invite_code: str | None, terms_version: str) -> dict:
    if ctx.repo.get_user_by_email(email):
        raise Problem(409, "email_taken", "An account with this email already exists.",
                      errors=[{"field": "email", "code": "email_taken"}])
    wg = wg_service.find_by_invite(ctx, invite_code) if invite_code else None  # validate before creating
    now = ctx.now().isoformat()
    user = {"id": new_id("u"), "name": name, "email": email.lower(), "password_hash": hash_password(password),
            "created_at": now, "terms_version": terms_version, "consent_at": now}
    ctx.repo.add_user(user)
    ctx.repo.add_consent({"user_id": user["id"], "kind": "terms", "value": terms_version, "at": now})
    if wg:
        wg_service.join_wg(ctx, user["id"], invite_code)
    return _issue_tokens(ctx, user)


def login(ctx: Context, email: str, password: str) -> dict:
    key = email.strip().lower()
    now = datetime.now(timezone.utc)
    with ctx.lock:
        failures = ctx.failed_logins[key]
        while failures and now - failures[0] > LOGIN_WINDOW:
            failures.popleft()
        if len(failures) >= MAX_FAILED_LOGINS:
            raise Problem(429, "too_many_attempts", "Too many failed attempts. Try again later.",
                          headers={"Retry-After": str(int((failures[0] + LOGIN_WINDOW - now).total_seconds()) + 1)})
    user = ctx.repo.get_user_by_email(key)
    if user is None or not verify_password(user["password_hash"], password):
        with ctx.lock:
            ctx.failed_logins[key].append(now)
        raise Problem(401, "invalid_credentials", "Email or password is wrong.")
    with ctx.lock:
        ctx.failed_logins.pop(key, None)
    return _issue_tokens(ctx, user)


def refresh(ctx: Context, refresh_token: str) -> dict:
    h = token_hash(refresh_token)
    record = ctx.repo.get_refresh_token(h)
    if (record is None or record["revoked"]
            or datetime.fromisoformat(record["expires_at"]) <= datetime.now(timezone.utc)):
        raise Problem(401, "invalid_refresh_token", "Sign in again.")
    user = ctx.repo.get_user(record["user_id"])
    if user is None:
        raise Problem(401, "invalid_refresh_token", "Sign in again.")
    ctx.repo.revoke_refresh_token(h)  # rotation
    return _issue_tokens(ctx, user)


def logout(ctx: Context, refresh_token: str) -> None:
    ctx.repo.revoke_refresh_token(token_hash(refresh_token))


def me(ctx: Context, user: dict) -> dict:
    wg = wg_service.current_wg(ctx, user["id"])
    return {
        "id": user["id"], "name": user["name"], "email": user["email"],
        "has_profile": ctx.repo.get_profile(user["id"]) is not None,
        "wg": {"id": wg["id"], "name": wg["name"]} if wg else None,
        "settings": ctx.user_settings(user["id"]),
    }


def update_settings(ctx: Context, user_id: str, changes: dict) -> dict:
    current = ctx.user_settings(user_id)
    if "improve_recommendations" in changes and changes["improve_recommendations"] != current["improve_recommendations"]:
        ctx.repo.add_consent({"user_id": user_id, "kind": "improve_recommendations",
                              "value": changes["improve_recommendations"], "at": ctx.now().isoformat()})
    current.update(changes)
    ctx.repo.save_settings(user_id, current)
    return current


def export(ctx: Context, user: dict) -> dict:
    uid = user["id"]
    membership = ctx.repo.get_membership(uid)
    return {
        "exported_at": ctx.now().isoformat(),
        "account": {k: v for k, v in user.items() if k != "password_hash"},
        "settings": ctx.user_settings(uid),
        "consent_log": ctx.repo.list_consents(uid),
        "profile": ctx.repo.get_profile(uid),
        "plan": ctx.repo.get_recommendations(uid),
        "habit_statuses": ctx.repo.get_user_habits(uid),
        "check_ins": ctx.repo.list_check_ins([uid]),
        "quick_wins": ctx.repo.get_quick_wins(uid),
        "wg_membership": membership,
    }


def delete(ctx: Context, user_id: str) -> None:
    if ctx.repo.get_membership(user_id):
        wg_service.leave_wg(ctx, user_id)
    ctx.repo.revoke_user_tokens(user_id)
    ctx.repo.delete_user_data(user_id)
