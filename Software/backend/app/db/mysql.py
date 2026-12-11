"""MySQL / MariaDB implementation of the Repository interface.

Selected with HEC_DATABASE_URL=mysql://user:password@host:3306/dbname (for XAMPP:
mysql://root@127.0.0.1:3306/hec). The schema is in migrations/001_init.sql and
is applied on startup. Records going in and out are the same plain dicts the
in-memory store uses (dates and times as ISO strings), so services and routers
do not know which store they talk to.

Type handling: DATETIME columns hold UTC and come back as Europe/Berlin ISO
strings; BOOLEAN (TINYINT(1)) columns come back as bool; JSON columns are
decoded.
"""

from __future__ import annotations

import json
import queue
import threading
from collections import deque
from contextlib import contextmanager
from datetime import date, datetime, timezone
from typing import Any, Iterable

import pymysql
from pymysql.cursors import DictCursor

from ..config import BERLIN
from ..repository import Record, Repository
from . import connect_args, migrate

PROFILE_COLUMNS = [
    "household_size", "flat_size", "postcode_region", "yearly_kwh", "hot_water", "shower_duration", "heating",
    "appliances", "laundry_loads_per_week", "dishwasher_runs_per_week", "home_slots", "washer_has_delay_timer",
    "focus_areas", "nudge_frequency", "created_on", "updated_at",
]
SETTINGS_COLUMNS = ["share_progress_with_wg", "improve_recommendations", "reminders"]
BOOL_COLUMNS = {"revoked", "share_progress_with_wg", "improve_recommendations", "reminders", "fallback",
                "washer_has_delay_timer", "is_stale"}
JSON_COLUMNS = {"value", "appliances", "focus_areas", "home_slots", "pairs_with"}


def _dt(value: str | None) -> datetime | None:
    """ISO string with offset -> naive UTC datetime for a DATETIME column."""
    if value is None:
        return None
    dt = datetime.fromisoformat(value)
    if dt.tzinfo is None:
        return dt
    return dt.astimezone(timezone.utc).replace(tzinfo=None)


def _json(value: Any) -> str | None:
    return None if value is None else json.dumps(value)


def _out(key: str, value: Any) -> Any:
    if value is None:
        return None
    if isinstance(value, datetime):
        return value.replace(tzinfo=timezone.utc).astimezone(BERLIN).isoformat()
    if isinstance(value, date):
        return value.isoformat()
    if key in BOOL_COLUMNS:
        return bool(value)
    if key in JSON_COLUMNS and isinstance(value, (str, bytes)):
        return json.loads(value)
    return value


def _row(row: dict | None) -> Record | None:
    return {k: _out(k, v) for k, v in row.items()} if row is not None else None


class MySQLRepository(Repository):
    METRIC_BUFFER = 10_000

    def __init__(self, url: str, *, pool_size: int = 5, run_migrations: bool = True) -> None:
        self._args = {**connect_args(url), "cursorclass": DictCursor}
        self._idle: queue.LifoQueue = queue.LifoQueue(maxsize=pool_size)
        # Request metrics stay in memory and are aggregated, never written per request (TECH_STACK 5.3).
        self._metrics: deque[Record] = deque(maxlen=self.METRIC_BUFFER)
        self._metrics_lock = threading.Lock()
        if run_migrations:
            with self._conn() as conn:
                migrate(conn)

    # ---- connections -----------------------------------------------------------
    @contextmanager
    def _conn(self):
        try:
            conn = self._idle.get_nowait()
            conn.ping(reconnect=True)
        except queue.Empty:
            conn = pymysql.connect(**self._args)
        try:
            yield conn
        except Exception:
            conn.rollback()
            raise
        try:
            self._idle.put_nowait(conn)
        except queue.Full:
            conn.close()

    @contextmanager
    def _tx(self):
        """A cursor inside one transaction (commit on success, rollback on error)."""
        with self._conn() as conn:
            conn.begin()
            with conn.cursor() as cur:
                yield cur
            conn.commit()

    def close(self) -> None:
        while not self._idle.empty():
            self._idle.get_nowait().close()

    def _one(self, sql: str, params: tuple = ()) -> Record | None:
        with self._conn() as conn, conn.cursor() as cur:
            cur.execute(sql, params)
            return _row(cur.fetchone())

    def _all(self, sql: str, params: tuple = ()) -> list[Record]:
        with self._conn() as conn, conn.cursor() as cur:
            cur.execute(sql, params)
            return [_row(r) for r in cur.fetchall()]

    def _exec(self, sql: str, params: tuple | dict = ()) -> int:
        with self._conn() as conn, conn.cursor() as cur:  # autocommit
            return cur.execute(sql, params)

    # ---- users ---------------------------------------------------------------
    def add_user(self, user):
        self._exec(
            """INSERT INTO users (id, name, email, password_hash, created_at, terms_version, consent_at)
               VALUES (%s, %s, %s, %s, %s, %s, %s)
               ON DUPLICATE KEY UPDATE name = VALUES(name), email = VALUES(email),
                   password_hash = VALUES(password_hash), terms_version = VALUES(terms_version),
                   consent_at = VALUES(consent_at)""",
            (user["id"], user["name"], user["email"], user["password_hash"], _dt(user["created_at"]),
             user["terms_version"], _dt(user["consent_at"])))

    def get_user(self, user_id):
        return self._one("SELECT * FROM users WHERE id = %s", (user_id,))

    def get_user_by_email(self, email):
        return self._one("SELECT * FROM users WHERE email = %s", (email.strip().lower(),))  # _ci collation

    def update_user(self, user):
        self.add_user(user)

    def delete_user_data(self, user_id):
        # Every personal table cascades from users.
        self._exec("DELETE FROM users WHERE id = %s", (user_id,))

    def list_user_ids(self):
        return [r["id"] for r in self._all("SELECT id FROM users ORDER BY created_at")]

    # ---- refresh tokens ------------------------------------------------------
    def add_refresh_token(self, token_hash, record):
        self._exec("INSERT INTO refresh_tokens (token_hash, user_id, expires_at, revoked) VALUES (%s, %s, %s, %s)",
                   (token_hash, record["user_id"], _dt(record["expires_at"]), record["revoked"]))

    def get_refresh_token(self, token_hash):
        return self._one("SELECT user_id, expires_at, revoked FROM refresh_tokens WHERE token_hash = %s",
                         (token_hash,))

    def revoke_refresh_token(self, token_hash):
        self._exec("UPDATE refresh_tokens SET revoked = TRUE WHERE token_hash = %s", (token_hash,))

    def revoke_user_tokens(self, user_id):
        self._exec("UPDATE refresh_tokens SET revoked = TRUE WHERE user_id = %s", (user_id,))

    # ---- settings and consent ------------------------------------------------
    def get_settings(self, user_id):
        return self._one(f"SELECT {', '.join(SETTINGS_COLUMNS)} FROM settings WHERE user_id = %s", (user_id,))

    def save_settings(self, user_id, settings):
        self._exec(
            """INSERT INTO settings (user_id, share_progress_with_wg, improve_recommendations, reminders)
               VALUES (%s, %s, %s, %s)
               ON DUPLICATE KEY UPDATE share_progress_with_wg = VALUES(share_progress_with_wg),
                   improve_recommendations = VALUES(improve_recommendations), reminders = VALUES(reminders)""",
            (user_id, settings["share_progress_with_wg"], settings["improve_recommendations"], settings["reminders"]))

    def add_consent(self, record):
        self._exec("INSERT INTO consent_log (user_id, kind, value, at) VALUES (%s, %s, %s, %s)",
                   (record["user_id"], record["kind"], _json(record["value"]), _dt(record["at"])))

    def list_consents(self, user_id):
        return self._all("SELECT user_id, kind, value, at FROM consent_log WHERE user_id = %s ORDER BY id",
                         (user_id,))

    # ---- profile / recommendations ---------------------------------------------
    def get_profile(self, user_id):
        return self._one(f"SELECT {', '.join(PROFILE_COLUMNS)} FROM profiles WHERE user_id = %s", (user_id,))

    def save_profile(self, user_id, profile):
        values = []
        for col in PROFILE_COLUMNS:
            value = profile.get(col)
            if col in ("appliances", "focus_areas"):
                value = _json(value or [])
            elif col == "home_slots":
                value = _json(value)
            elif col == "updated_at":
                value = _dt(value)
            values.append(value)
        cols = ", ".join(PROFILE_COLUMNS)
        updates = ", ".join(f"{c} = VALUES({c})" for c in PROFILE_COLUMNS)
        self._exec(f"""INSERT INTO profiles (user_id, {cols}) VALUES (%s, {', '.join(['%s'] * len(PROFILE_COLUMNS))})
                       ON DUPLICATE KEY UPDATE {updates}""", (user_id, *values))

    def get_recommendations(self, user_id):
        head = self._one("SELECT model_source, forecast_source, fallback, computed_at FROM recommendations "
                         "WHERE user_id = %s", (user_id,))
        if head is None:
            return None
        head["items"] = self._all("SELECT code, relevance, co2_kg_per_year, why_this FROM recommendation_items "
                                  "WHERE user_id = %s ORDER BY position", (user_id,))
        return head

    def save_recommendations(self, user_id, rec):
        with self._tx() as cur:
            cur.execute(
                """INSERT INTO recommendations (user_id, model_source, forecast_source, fallback, computed_at)
                   VALUES (%s, %s, %s, %s, %s)
                   ON DUPLICATE KEY UPDATE model_source = VALUES(model_source),
                       forecast_source = VALUES(forecast_source), fallback = VALUES(fallback),
                       computed_at = VALUES(computed_at)""",
                (user_id, rec.get("model_source"), rec.get("forecast_source"), rec["fallback"],
                 _dt(rec["computed_at"])))
            cur.execute("DELETE FROM recommendation_items WHERE user_id = %s", (user_id,))
            for position, item in enumerate(rec["items"]):
                cur.execute(
                    """INSERT INTO recommendation_items (user_id, position, code, relevance, co2_kg_per_year, why_this)
                       VALUES (%s, %s, %s, %s, %s, %s)""",
                    (user_id, position, item["code"], item.get("relevance"), item.get("co2_kg_per_year"),
                     item.get("why_this")))

    # ---- habit statuses ------------------------------------------------------
    def get_user_habits(self, user_id):
        rows = self._all("SELECT code, status, started_on, dismissed_until, co2_kg_per_year FROM user_habits "
                         "WHERE user_id = %s", (user_id,))
        return {r.pop("code"): r for r in rows}

    def save_user_habit(self, user_id, code, record):
        self._exec(
            """INSERT INTO user_habits (user_id, code, status, started_on, dismissed_until, co2_kg_per_year)
               VALUES (%s, %s, %s, %s, %s, %s)
               ON DUPLICATE KEY UPDATE status = VALUES(status), started_on = VALUES(started_on),
                   dismissed_until = VALUES(dismissed_until), co2_kg_per_year = VALUES(co2_kg_per_year)""",
            (user_id, code, record["status"], record.get("started_on"), record.get("dismissed_until"),
             record.get("co2_kg_per_year")))

    # ---- check-ins -----------------------------------------------------------
    def upsert_check_in(self, record):
        self._exec(
            """INSERT INTO check_ins (user_id, code, date, occurred_at, state, co2_saved_kg)
               VALUES (%s, %s, %s, %s, %s, %s)
               ON DUPLICATE KEY UPDATE occurred_at = VALUES(occurred_at), state = VALUES(state),
                   co2_saved_kg = VALUES(co2_saved_kg)""",
            (record["user_id"], record["code"], record["date"], _dt(record.get("occurred_at")), record["state"],
             record.get("co2_saved_kg")))

    def delete_check_in(self, user_id, code, date_):
        return self._exec("DELETE FROM check_ins WHERE user_id = %s AND code = %s AND date = %s",
                          (user_id, code, date_)) > 0

    def list_check_ins(self, user_ids: Iterable[str], code=None, start=None, end=None):
        ids = list(user_ids)
        if not ids:
            return []
        sql = ("SELECT user_id, code, date, occurred_at, state, co2_saved_kg FROM check_ins "
               f"WHERE user_id IN ({', '.join(['%s'] * len(ids))})")
        params: list = list(ids)
        if code is not None:
            sql += " AND code = %s"
            params.append(code)
        if start is not None:
            sql += " AND date >= %s"
            params.append(start)
        if end is not None:
            sql += " AND date <= %s"
            params.append(end)
        return self._all(sql + " ORDER BY date, code", tuple(params))

    # ---- quick wins ----------------------------------------------------------
    def get_quick_wins(self, user_id):
        return {r["code"]: r["done_at"] for r in self._all(
            "SELECT code, done_at FROM quick_wins WHERE user_id = %s", (user_id,))}

    def set_quick_win(self, user_id, code, done_at):
        if done_at is None:
            self._exec("DELETE FROM quick_wins WHERE user_id = %s AND code = %s", (user_id, code))
        else:
            self._exec("""INSERT INTO quick_wins (user_id, code, done_at) VALUES (%s, %s, %s)
                          ON DUPLICATE KEY UPDATE done_at = VALUES(done_at)""", (user_id, code, done_at))

    # ---- WGs -----------------------------------------------------------------
    def _load_wg(self, row: Record | None) -> Record | None:
        if row is None:
            return None
        wg_id = row["id"]
        rules = self._all("SELECT rule_text AS text, habit_code FROM wg_agreement_rules WHERE wg_id = %s "
                          "ORDER BY position", (wg_id,))
        signed = [r["user_id"] for r in self._all(
            "SELECT user_id FROM wg_agreement_signatures WHERE wg_id = %s ORDER BY position", (wg_id,))]
        challenges = {r["month"]: {"habit_code": r["habit_code"], "goal": r["goal"]} for r in self._all(
            "SELECT month, habit_code, goal FROM wg_challenges WHERE wg_id = %s", (wg_id,))}
        return {**row, "agreement": {"rules": rules, "signed_by": signed}, "challenges": challenges}

    def add_wg(self, wg):
        self.update_wg(wg)

    def get_wg(self, wg_id):
        return self._load_wg(self._one("SELECT * FROM wgs WHERE id = %s", (wg_id,)))

    def get_wg_by_invite(self, invite_code):
        return self._load_wg(self._one("SELECT * FROM wgs WHERE invite_code = %s", (invite_code.strip().upper(),)))

    def update_wg(self, wg):
        with self._tx() as cur:
            cur.execute(
                """INSERT INTO wgs (id, name, invite_code, joined_count, created_at) VALUES (%s, %s, %s, %s, %s)
                   ON DUPLICATE KEY UPDATE name = VALUES(name), invite_code = VALUES(invite_code),
                       joined_count = VALUES(joined_count)""",
                (wg["id"], wg["name"], wg["invite_code"], wg["joined_count"], _dt(wg["created_at"])))
            cur.execute("DELETE FROM wg_agreement_rules WHERE wg_id = %s", (wg["id"],))
            for pos, rule in enumerate(wg["agreement"]["rules"]):
                cur.execute("INSERT INTO wg_agreement_rules (wg_id, position, rule_text, habit_code) "
                            "VALUES (%s, %s, %s, %s)", (wg["id"], pos, rule["text"], rule.get("habit_code")))
            cur.execute("DELETE FROM wg_agreement_signatures WHERE wg_id = %s", (wg["id"],))
            for pos, uid in enumerate(wg["agreement"]["signed_by"]):
                cur.execute("INSERT INTO wg_agreement_signatures (wg_id, user_id, position) VALUES (%s, %s, %s)",
                            (wg["id"], uid, pos))
            for month, ch in wg["challenges"].items():
                cur.execute("INSERT IGNORE INTO wg_challenges (wg_id, month, habit_code, goal) "  # fixed for the month
                            "VALUES (%s, %s, %s, %s)", (wg["id"], month, ch["habit_code"], ch["goal"]))

    def delete_wg(self, wg_id):
        self._exec("DELETE FROM wgs WHERE id = %s", (wg_id,))

    def get_membership(self, user_id):
        return self._one("SELECT user_id, wg_id, joined_at, seq, avatar_color FROM wg_members WHERE user_id = %s",
                         (user_id,))

    def add_member(self, user_id, membership):
        self._exec("""INSERT INTO wg_members (user_id, wg_id, joined_at, seq, avatar_color)
                      VALUES (%s, %s, %s, %s, %s)""",
                   (user_id, membership["wg_id"], _dt(membership["joined_at"]), membership["seq"],
                    membership["avatar_color"]))

    def remove_member(self, user_id):
        self._exec("DELETE FROM wg_members WHERE user_id = %s", (user_id,))

    def list_members(self, wg_id):
        return self._all("SELECT user_id, wg_id, joined_at, seq, avatar_color FROM wg_members WHERE wg_id = %s "
                         "ORDER BY joined_at, seq", (wg_id,))

    # ---- grid ----------------------------------------------------------------
    def save_grid_day(self, day):
        with self._tx() as cur:
            cur.execute(
                """INSERT INTO grid_days (date, kind, source, generated_at, is_stale) VALUES (%s, %s, %s, %s, %s)
                   ON DUPLICATE KEY UPDATE kind = VALUES(kind), source = VALUES(source),
                       generated_at = VALUES(generated_at), is_stale = VALUES(is_stale)""",
                (day["date"], day["kind"], day["source"], _dt(day.get("generated_at")), day.get("is_stale", False)))
            cur.execute("DELETE FROM grid_hours WHERE date = %s", (day["date"],))
            cur.executemany("INSERT INTO grid_hours (date, hour, grams_per_kwh) VALUES (%s, %s, %s)",
                            [(day["date"], hour, grams) for hour, grams in enumerate(day["grams_per_kwh"])])
            cur.execute("DELETE FROM green_windows WHERE date = %s", (day["date"],))
            for w in day["windows"]:
                cur.execute(
                    """INSERT INTO green_windows (date, window_id, start_hour, end_hour, mean_grams_per_kwh, grid_status)
                       VALUES (%s, %s, %s, %s, %s, %s)""",
                    (day["date"], int(w["id"]), w["start_hour"], w["end_hour"], w["mean_grams_per_kwh"],
                     w.get("grid_status")))

    def get_grid_day(self, date_):
        day = self._one("SELECT date, kind, source, generated_at, is_stale FROM grid_days WHERE date = %s", (date_,))
        if day is None:
            return None
        grams = [None] * 24
        for r in self._all("SELECT hour, grams_per_kwh FROM grid_hours WHERE date = %s", (date_,)):
            grams[r["hour"]] = r["grams_per_kwh"]
        day["grams_per_kwh"] = grams
        day["windows"] = [
            {"id": r["window_id"], "start_hour": r["start_hour"], "end_hour": r["end_hour"],
             "mean_grams_per_kwh": r["mean_grams_per_kwh"], "grid_status": r["grid_status"]}
            for r in self._all("SELECT * FROM green_windows WHERE date = %s ORDER BY mean_grams_per_kwh, window_id",
                               (date_,))
        ]
        return day

    def get_meta(self, key):
        row = self._one("SELECT value FROM app_meta WHERE meta_key = %s", (key,))
        return row["value"] if row else None

    def set_meta(self, key, value):
        self._exec("""INSERT INTO app_meta (meta_key, value) VALUES (%s, %s)
                      ON DUPLICATE KEY UPDATE value = VALUES(value)""", (key, _json(value)))

    # ---- adherence -----------------------------------------------------------
    def get_adherence(self, user_id):
        rows = self._all("SELECT code, status, prompt_action, rolling_2wk_rate, weeks_tracked, computed_at "
                         "FROM adherence WHERE user_id = %s", (user_id,))
        return {r.pop("code"): r for r in rows}

    def save_adherence(self, user_id, code, record):
        self._exec(
            """INSERT INTO adherence (user_id, code, status, prompt_action, rolling_2wk_rate, weeks_tracked, computed_at)
               VALUES (%s, %s, %s, %s, %s, %s, %s)
               ON DUPLICATE KEY UPDATE status = VALUES(status), prompt_action = VALUES(prompt_action),
                   rolling_2wk_rate = VALUES(rolling_2wk_rate), weeks_tracked = VALUES(weeks_tracked),
                   computed_at = VALUES(computed_at)""",
            (user_id, code, record.get("status"), record.get("prompt_action"), record.get("rolling_2wk_rate"),
             record.get("weeks_tracked"), _dt(record["computed_at"])))

    # ---- metrics -------------------------------------------------------------
    def record_metric(self, record):
        with self._metrics_lock:
            self._metrics.append(dict(record))

    def list_metrics(self):
        with self._metrics_lock:
            return list(self._metrics)
