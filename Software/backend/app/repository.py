"""Storage behind one interface.

The API only talks to `Repository`. Two implementations exist today:

* `InMemoryRepository`  - for tests and local development.
* `JsonFileRepository`  - the same, but every write is saved to one JSON file.
* `PostgresRepository`  - PostgreSQL (app/db/postgres.py, schema in app/db/migrations).

Routers and services only see `Repository`, so they do not change with the store.
Records are plain dicts with JSON-safe values (ISO strings for dates).
"""

from __future__ import annotations

import copy
import json
import os
import tempfile
import threading
from abc import ABC, abstractmethod
from collections import deque
from typing import Any, Iterable

Record = dict[str, Any]


class Repository(ABC):
    # ---- users -------------------------------------------------------------
    @abstractmethod
    def add_user(self, user: Record) -> None: ...
    @abstractmethod
    def get_user(self, user_id: str) -> Record | None: ...
    @abstractmethod
    def get_user_by_email(self, email: str) -> Record | None: ...
    @abstractmethod
    def update_user(self, user: Record) -> None: ...
    @abstractmethod
    def delete_user_data(self, user_id: str) -> None:
        """Remove every personal row of a user (GDPR Art. 17)."""
    @abstractmethod
    def list_user_ids(self) -> list[str]: ...

    # ---- refresh tokens (stored by hash) -----------------------------------
    @abstractmethod
    def add_refresh_token(self, token_hash: str, record: Record) -> None: ...
    @abstractmethod
    def get_refresh_token(self, token_hash: str) -> Record | None: ...
    @abstractmethod
    def revoke_refresh_token(self, token_hash: str) -> None: ...
    @abstractmethod
    def revoke_user_tokens(self, user_id: str) -> None: ...

    # ---- settings and consent log ------------------------------------------
    @abstractmethod
    def get_settings(self, user_id: str) -> Record | None: ...
    @abstractmethod
    def save_settings(self, user_id: str, settings: Record) -> None: ...
    @abstractmethod
    def add_consent(self, record: Record) -> None: ...
    @abstractmethod
    def list_consents(self, user_id: str) -> list[Record]: ...

    # ---- questionnaire profile and R recommendations ------------------------
    @abstractmethod
    def get_profile(self, user_id: str) -> Record | None: ...
    @abstractmethod
    def save_profile(self, user_id: str, profile: Record) -> None: ...
    @abstractmethod
    def get_recommendations(self, user_id: str) -> Record | None: ...
    @abstractmethod
    def save_recommendations(self, user_id: str, rec: Record) -> None: ...

    # ---- habit statuses ----------------------------------------------------
    @abstractmethod
    def get_user_habits(self, user_id: str) -> dict[str, Record]: ...
    @abstractmethod
    def save_user_habit(self, user_id: str, code: str, record: Record) -> None: ...

    # ---- check-ins (unique per user, habit, date) ----------------------------
    @abstractmethod
    def upsert_check_in(self, record: Record) -> None: ...
    @abstractmethod
    def delete_check_in(self, user_id: str, code: str, date: str) -> bool: ...
    @abstractmethod
    def list_check_ins(
        self, user_ids: Iterable[str], code: str | None = None,
        start: str | None = None, end: str | None = None,
    ) -> list[Record]:
        """Inclusive date range on ISO dates."""

    # ---- quick wins --------------------------------------------------------
    @abstractmethod
    def get_quick_wins(self, user_id: str) -> dict[str, str]:
        """code -> done_at (ISO date)."""
    @abstractmethod
    def set_quick_win(self, user_id: str, code: str, done_at: str | None) -> None: ...

    # ---- WGs ---------------------------------------------------------------
    @abstractmethod
    def add_wg(self, wg: Record) -> None: ...
    @abstractmethod
    def get_wg(self, wg_id: str) -> Record | None: ...
    @abstractmethod
    def get_wg_by_invite(self, invite_code: str) -> Record | None: ...
    @abstractmethod
    def update_wg(self, wg: Record) -> None: ...
    @abstractmethod
    def delete_wg(self, wg_id: str) -> None: ...
    @abstractmethod
    def get_membership(self, user_id: str) -> Record | None: ...
    @abstractmethod
    def add_member(self, user_id: str, membership: Record) -> None: ...
    @abstractmethod
    def remove_member(self, user_id: str) -> None: ...
    @abstractmethod
    def list_members(self, wg_id: str) -> list[Record]:
        """Memberships of a WG (each has user_id), in join order."""

    # ---- grid intensity cache (written by the scheduled job from R) ----------
    @abstractmethod
    def save_grid_day(self, day: Record) -> None: ...
    @abstractmethod
    def get_grid_day(self, date: str) -> Record | None: ...
    @abstractmethod
    def get_meta(self, key: str) -> Any: ...
    @abstractmethod
    def set_meta(self, key: str, value: Any) -> None: ...

    # ---- R adherence results -----------------------------------------------
    @abstractmethod
    def get_adherence(self, user_id: str) -> dict[str, Record]: ...
    @abstractmethod
    def save_adherence(self, user_id: str, code: str, record: Record) -> None: ...

    # ---- request metrics (green software screen) ---------------------------
    @abstractmethod
    def record_metric(self, record: Record) -> None: ...
    @abstractmethod
    def list_metrics(self) -> list[Record]: ...


def _key(*parts: str) -> str:
    return "|".join(parts)


class InMemoryRepository(Repository):
    TABLES = (
        "users", "refresh_tokens", "settings", "consents", "profiles", "recommendations",
        "user_habits", "check_ins", "quick_wins", "wgs", "wg_members", "grid", "meta", "adherence",
    )
    METRIC_BUFFER = 10_000

    def __init__(self) -> None:
        self._lock = threading.RLock()
        self._t: dict[str, Any] = {name: {} for name in self.TABLES}
        self._t["consents"] = []
        self._metrics: deque[Record] = deque(maxlen=self.METRIC_BUFFER)

    # Hook for subclasses that persist state.
    def _commit(self) -> None:
        pass

    def _write(self, fn) -> None:
        with self._lock:
            fn()
            self._commit()

    @staticmethod
    def _copy(value):
        return copy.deepcopy(value)

    # ---- users -------------------------------------------------------------
    def add_user(self, user):
        self._write(lambda: self._t["users"].__setitem__(user["id"], self._copy(user)))

    def get_user(self, user_id):
        with self._lock:
            return self._copy(self._t["users"].get(user_id))

    def get_user_by_email(self, email):
        email = email.strip().lower()
        with self._lock:
            for user in self._t["users"].values():
                if user["email"].lower() == email:
                    return self._copy(user)
        return None

    def update_user(self, user):
        self.add_user(user)

    def list_user_ids(self):
        with self._lock:
            return list(self._t["users"].keys())

    def delete_user_data(self, user_id):
        def _do():
            t = self._t
            t["users"].pop(user_id, None)
            for table in ("settings", "profiles", "recommendations", "user_habits", "quick_wins", "adherence"):
                t[table].pop(user_id, None)
            t["check_ins"] = {k: v for k, v in t["check_ins"].items() if v["user_id"] != user_id}
            t["consents"] = [c for c in t["consents"] if c["user_id"] != user_id]
            for rec in t["refresh_tokens"].values():
                if rec["user_id"] == user_id:
                    rec["revoked"] = True
        self._write(_do)

    # ---- refresh tokens ----------------------------------------------------
    def add_refresh_token(self, token_hash, record):
        self._write(lambda: self._t["refresh_tokens"].__setitem__(token_hash, self._copy(record)))

    def get_refresh_token(self, token_hash):
        with self._lock:
            return self._copy(self._t["refresh_tokens"].get(token_hash))

    def revoke_refresh_token(self, token_hash):
        def _do():
            rec = self._t["refresh_tokens"].get(token_hash)
            if rec:
                rec["revoked"] = True
        self._write(_do)

    def revoke_user_tokens(self, user_id):
        def _do():
            for rec in self._t["refresh_tokens"].values():
                if rec["user_id"] == user_id:
                    rec["revoked"] = True
        self._write(_do)

    # ---- settings ----------------------------------------------------------
    def get_settings(self, user_id):
        with self._lock:
            return self._copy(self._t["settings"].get(user_id))

    def save_settings(self, user_id, settings):
        self._write(lambda: self._t["settings"].__setitem__(user_id, self._copy(settings)))

    def add_consent(self, record):
        self._write(lambda: self._t["consents"].append(self._copy(record)))

    def list_consents(self, user_id):
        with self._lock:
            return [self._copy(c) for c in self._t["consents"] if c["user_id"] == user_id]

    # ---- profile / recommendations -----------------------------------------
    def get_profile(self, user_id):
        with self._lock:
            return self._copy(self._t["profiles"].get(user_id))

    def save_profile(self, user_id, profile):
        self._write(lambda: self._t["profiles"].__setitem__(user_id, self._copy(profile)))

    def get_recommendations(self, user_id):
        with self._lock:
            return self._copy(self._t["recommendations"].get(user_id))

    def save_recommendations(self, user_id, rec):
        self._write(lambda: self._t["recommendations"].__setitem__(user_id, self._copy(rec)))

    # ---- habits ------------------------------------------------------------
    def get_user_habits(self, user_id):
        with self._lock:
            return self._copy(self._t["user_habits"].get(user_id, {}))

    def save_user_habit(self, user_id, code, record):
        self._write(lambda: self._t["user_habits"].setdefault(user_id, {}).__setitem__(code, self._copy(record)))

    # ---- check-ins ---------------------------------------------------------
    def upsert_check_in(self, record):
        key = _key(record["user_id"], record["code"], record["date"])
        self._write(lambda: self._t["check_ins"].__setitem__(key, self._copy(record)))

    def delete_check_in(self, user_id, code, date):
        removed = []
        self._write(lambda: removed.append(self._t["check_ins"].pop(_key(user_id, code, date), None)))
        return removed[0] is not None

    def list_check_ins(self, user_ids, code=None, start=None, end=None):
        ids = set(user_ids)
        with self._lock:
            rows = [
                self._copy(r) for r in self._t["check_ins"].values()
                if r["user_id"] in ids
                and (code is None or r["code"] == code)
                and (start is None or r["date"] >= start)
                and (end is None or r["date"] <= end)
            ]
        return sorted(rows, key=lambda r: (r["date"], r["code"]))

    # ---- quick wins --------------------------------------------------------
    def get_quick_wins(self, user_id):
        with self._lock:
            return self._copy(self._t["quick_wins"].get(user_id, {}))

    def set_quick_win(self, user_id, code, done_at):
        def _do():
            wins = self._t["quick_wins"].setdefault(user_id, {})
            if done_at is None:
                wins.pop(code, None)
            else:
                wins[code] = done_at
        self._write(_do)

    # ---- WGs ---------------------------------------------------------------
    def add_wg(self, wg):
        self._write(lambda: self._t["wgs"].__setitem__(wg["id"], self._copy(wg)))

    def get_wg(self, wg_id):
        with self._lock:
            return self._copy(self._t["wgs"].get(wg_id))

    def get_wg_by_invite(self, invite_code):
        code = invite_code.strip().upper()
        with self._lock:
            for wg in self._t["wgs"].values():
                if wg["invite_code"] == code:
                    return self._copy(wg)
        return None

    def update_wg(self, wg):
        self.add_wg(wg)

    def delete_wg(self, wg_id):
        self._write(lambda: self._t["wgs"].pop(wg_id, None))

    def get_membership(self, user_id):
        with self._lock:
            return self._copy(self._t["wg_members"].get(user_id))

    def add_member(self, user_id, membership):
        self._write(lambda: self._t["wg_members"].__setitem__(user_id, {**self._copy(membership), "user_id": user_id}))

    def remove_member(self, user_id):
        self._write(lambda: self._t["wg_members"].pop(user_id, None))

    def list_members(self, wg_id):
        with self._lock:
            rows = [self._copy(m) for m in self._t["wg_members"].values() if m["wg_id"] == wg_id]
        return sorted(rows, key=lambda m: (m["joined_at"], m["seq"]))

    # ---- grid / meta -------------------------------------------------------
    def save_grid_day(self, day):
        self._write(lambda: self._t["grid"].__setitem__(day["date"], self._copy(day)))

    def get_grid_day(self, date):
        with self._lock:
            return self._copy(self._t["grid"].get(date))

    def get_meta(self, key):
        with self._lock:
            return self._copy(self._t["meta"].get(key))

    def set_meta(self, key, value):
        self._write(lambda: self._t["meta"].__setitem__(key, self._copy(value)))

    # ---- adherence ---------------------------------------------------------
    def get_adherence(self, user_id):
        with self._lock:
            return self._copy(self._t["adherence"].get(user_id, {}))

    def save_adherence(self, user_id, code, record):
        self._write(lambda: self._t["adherence"].setdefault(user_id, {}).__setitem__(code, self._copy(record)))

    # ---- metrics (kept in memory only; aggregated, never persisted raw) -----
    def record_metric(self, record):
        with self._lock:
            self._metrics.append(dict(record))

    def list_metrics(self):
        with self._lock:
            return list(self._metrics)


class JsonFileRepository(InMemoryRepository):
    """In-memory store that writes its whole state to a JSON file after each change.

    Good enough for a single-process pilot; swap for PostgreSQL when the
    database is introduced.
    """

    def __init__(self, path: str) -> None:
        super().__init__()
        self._path = path
        if os.path.exists(path):
            with open(path, encoding="utf-8") as fh:
                data = json.load(fh)
            for name in self.TABLES:
                if name in data:
                    self._t[name] = data[name]

    def _commit(self) -> None:
        directory = os.path.dirname(os.path.abspath(self._path))
        os.makedirs(directory, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=directory, prefix=".hec-store-", suffix=".json")
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(self._t, fh, ensure_ascii=False)
        os.replace(tmp, self._path)


def make_repository(store: str) -> Repository:
    """`memory`, a postgresql:// URL, or a path to a JSON file."""
    if store == "memory":
        return InMemoryRepository()
    if store.startswith(("postgresql://", "postgres://")):
        from .db.postgres import PostgresRepository  # psycopg is only needed for this store
        return PostgresRepository(store)
    return JsonFileRepository(store)
