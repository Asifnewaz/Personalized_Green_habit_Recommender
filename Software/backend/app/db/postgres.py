"""PostgreSQL implementation of the Repository interface.

Selected with HEC_STORE=postgresql://user:pass@host:5432/dbname. The schema is in
migrations/001_init.sql and is applied on startup. Records going in and out are
the same plain dicts the in-memory store uses (dates and times as ISO strings),
so services and routers do not know which store they talk to.
"""

from __future__ import annotations

import threading
from collections import deque
from datetime import date, datetime
from typing import Any, Iterable

from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool

from ..repository import Record, Repository
from . import migrate

PROFILE_COLUMNS = [
    "household_size", "flat_size", "postcode_region", "yearly_kwh", "hot_water", "shower_duration", "heating",
    "appliances", "laundry_loads_per_week", "dishwasher_runs_per_week", "home_slots", "washer_has_delay_timer",
    "focus_areas", "nudge_frequency", "created_on", "updated_at",
]
SETTINGS_COLUMNS = ["share_progress_with_wg", "improve_recommendations", "reminders"]


def _iso(value: Any) -> Any:
    return value.isoformat() if isinstance(value, (date, datetime)) else value


def _row(row: dict | None) -> Record | None:
    return {k: _iso(v) for k, v in row.items()} if row is not None else None


class PostgresRepository(Repository):
    METRIC_BUFFER = 10_000

    def __init__(self, dsn: str, *, min_size: int = 1, max_size: int = 5, run_migrations: bool = True) -> None:
        def configure(conn):
            conn.execute("SET TIME ZONE 'Europe/Berlin'")  # timestamps come back with the Berlin offset
            conn.commit()

        self._pool = ConnectionPool(dsn, min_size=min_size, max_size=max_size, open=True,
                                    kwargs={"row_factory": dict_row}, configure=configure)
        # Request metrics stay in memory and are aggregated, never written per request (TECH_STACK 5.3).
        self._metrics: deque[Record] = deque(maxlen=self.METRIC_BUFFER)
        self._metrics_lock = threading.Lock()
        if run_migrations:
            with self._pool.connection() as conn:
                migrate(conn)

    def close(self) -> None:
        self._pool.close()

    # ---- helpers -------------------------------------------------------------
    def _one(self, sql: str, params: tuple = ()) -> Record | None:
        with self._pool.connection() as conn:
            return _row(conn.execute(sql, params).fetchone())

    def _all(self, sql: str, params: tuple = ()) -> list[Record]:
        with self._pool.connection() as conn:
            return [_row(r) for r in conn.execute(sql, params).fetchall()]

    def _exec(self, sql: str, params: tuple = ()) -> int:
        with self._pool.connection() as conn:  # commits on exit
            return conn.execute(sql, params).rowcount

    # ---- users ---------------------------------------------------------------
    def add_user(self, user):
        self._exec(
            """INSERT INTO users (id, name, email, password_hash, created_at, terms_version, consent_at)
               VALUES (%(id)s, %(name)s, %(email)s, %(password_hash)s, %(created_at)s, %(terms_version)s,
                       %(consent_at)s)
               ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, email = EXCLUDED.email,
                   password_hash = EXCLUDED.password_hash, terms_version = EXCLUDED.terms_version,
                   consent_at = EXCLUDED.consent_at""", user)

    def get_user(self, user_id):
        return self._one("SELECT * FROM users WHERE id = %s", (user_id,))

    def get_user_by_email(self, email):
        return self._one("SELECT * FROM users WHERE lower(email) = lower(%s)", (email.strip(),))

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
                   (token_hash, record["user_id"], record["expires_at"], record["revoked"]))

    def get_refresh_token(self, token_hash):
        return self._one("SELECT user_id, expires_at, revoked FROM refresh_tokens WHERE token_hash = %s",
                         (token_hash,))

    def revoke_refresh_token(self, token_hash):
        self._exec("UPDATE refresh_tokens SET revoked = true WHERE token_hash = %s", (token_hash,))

    def revoke_user_tokens(self, user_id):
        self._exec("UPDATE refresh_tokens SET revoked = true WHERE user_id = %s", (user_id,))

    # ---- settings and consent ------------------------------------------------
    def get_settings(self, user_id):
        return self._one(f"SELECT {', '.join(SETTINGS_COLUMNS)} FROM settings WHERE user_id = %s", (user_id,))

    def save_settings(self, user_id, settings):
        self._exec(
            """INSERT INTO settings (user_id, share_progress_with_wg, improve_recommendations, reminders)
               VALUES (%s, %s, %s, %s)
               ON CONFLICT (user_id) DO UPDATE SET share_progress_with_wg = EXCLUDED.share_progress_with_wg,
                   improve_recommendations = EXCLUDED.improve_recommendations, reminders = EXCLUDED.reminders""",
            (user_id, settings["share_progress_with_wg"], settings["improve_recommendations"], settings["reminders"]))

    def add_consent(self, record):
        self._exec("INSERT INTO consent_log (user_id, kind, value, at) VALUES (%s, %s, %s, %s)",
                   (record["user_id"], record["kind"], Jsonb(record["value"]), record["at"]))

    def list_consents(self, user_id):
        return self._all("SELECT user_id, kind, value, at FROM consent_log WHERE user_id = %s ORDER BY id",
                         (user_id,))

    # ---- profile / recommendations ---------------------------------------------
    def get_profile(self, user_id):
        return self._one(f"SELECT {', '.join(PROFILE_COLUMNS)} FROM profiles WHERE user_id = %s", (user_id,))

    def save_profile(self, user_id, profile):
        values = [Jsonb(profile.get(c)) if c == "home_slots" and profile.get(c) is not None else profile.get(c)
                  for c in PROFILE_COLUMNS]
        cols = ", ".join(PROFILE_COLUMNS)
        updates = ", ".join(f"{c} = EXCLUDED.{c}" for c in PROFILE_COLUMNS)
        self._exec(f"""INSERT INTO profiles (user_id, {cols}) VALUES (%s, {', '.join(['%s'] * len(PROFILE_COLUMNS))})
                       ON CONFLICT (user_id) DO UPDATE SET {updates}""", (user_id, *values))

    def get_recommendations(self, user_id):
        head = self._one("SELECT model_source, forecast_source, fallback, computed_at FROM recommendations "
                         "WHERE user_id = %s", (user_id,))
        if head is None:
            return None
        head["items"] = self._all("SELECT code, relevance, co2_kg_per_year, why_this FROM recommendation_items "
                                  "WHERE user_id = %s ORDER BY rank", (user_id,))
        return head

    def save_recommendations(self, user_id, rec):
        with self._pool.connection() as conn, conn.transaction():
            conn.execute(
                """INSERT INTO recommendations (user_id, model_source, forecast_source, fallback, computed_at)
                   VALUES (%s, %s, %s, %s, %s)
                   ON CONFLICT (user_id) DO UPDATE SET model_source = EXCLUDED.model_source,
                       forecast_source = EXCLUDED.forecast_source, fallback = EXCLUDED.fallback,
                       computed_at = EXCLUDED.computed_at""",
                (user_id, rec.get("model_source"), rec.get("forecast_source"), rec["fallback"], rec["computed_at"]))
            conn.execute("DELETE FROM recommendation_items WHERE user_id = %s", (user_id,))
            for rank, item in enumerate(rec["items"]):
                conn.execute(
                    """INSERT INTO recommendation_items (user_id, rank, code, relevance, co2_kg_per_year, why_this)
                       VALUES (%s, %s, %s, %s, %s, %s)""",
                    (user_id, rank, item["code"], item.get("relevance"), item.get("co2_kg_per_year"),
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
               ON CONFLICT (user_id, code) DO UPDATE SET status = EXCLUDED.status, started_on = EXCLUDED.started_on,
                   dismissed_until = EXCLUDED.dismissed_until, co2_kg_per_year = EXCLUDED.co2_kg_per_year""",
            (user_id, code, record["status"], record.get("started_on"), record.get("dismissed_until"),
             record.get("co2_kg_per_year")))

    # ---- check-ins -----------------------------------------------------------
    def upsert_check_in(self, record):
        self._exec(
            """INSERT INTO check_ins (user_id, code, date, occurred_at, state, co2_saved_kg)
               VALUES (%(user_id)s, %(code)s, %(date)s, %(occurred_at)s, %(state)s, %(co2_saved_kg)s)
               ON CONFLICT (user_id, code, date) DO UPDATE SET occurred_at = EXCLUDED.occurred_at,
                   state = EXCLUDED.state, co2_saved_kg = EXCLUDED.co2_saved_kg""",
            {"occurred_at": None, "co2_saved_kg": None, **record})

    def delete_check_in(self, user_id, code, date):
        return self._exec("DELETE FROM check_ins WHERE user_id = %s AND code = %s AND date = %s",
                          (user_id, code, date)) > 0

    def list_check_ins(self, user_ids: Iterable[str], code=None, start=None, end=None):
        return self._all(
            """SELECT user_id, code, date, occurred_at, state, co2_saved_kg FROM check_ins
               WHERE user_id = ANY(%s) AND (%s::text IS NULL OR code = %s)
                 AND (%s::date IS NULL OR date >= %s::date) AND (%s::date IS NULL OR date <= %s::date)
               ORDER BY date, code""",
            (list(user_ids), code, code, start, start, end, end))

    # ---- quick wins ----------------------------------------------------------
    def get_quick_wins(self, user_id):
        return {r["code"]: r["done_at"] for r in self._all(
            "SELECT code, done_at FROM quick_wins WHERE user_id = %s", (user_id,))}

    def set_quick_win(self, user_id, code, done_at):
        if done_at is None:
            self._exec("DELETE FROM quick_wins WHERE user_id = %s AND code = %s", (user_id, code))
        else:
            self._exec("""INSERT INTO quick_wins (user_id, code, done_at) VALUES (%s, %s, %s)
                          ON CONFLICT (user_id, code) DO UPDATE SET done_at = EXCLUDED.done_at""",
                       (user_id, code, done_at))

    # ---- WGs -----------------------------------------------------------------
    def _load_wg(self, row: Record | None) -> Record | None:
        if row is None:
            return None
        wg_id = row["id"]
        rules = self._all("SELECT text, habit_code FROM wg_agreement_rules WHERE wg_id = %s ORDER BY position",
                          (wg_id,))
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
        return self._load_wg(self._one("SELECT * FROM wgs WHERE invite_code = upper(%s)", (invite_code.strip(),)))

    def update_wg(self, wg):
        with self._pool.connection() as conn, conn.transaction():
            conn.execute(
                """INSERT INTO wgs (id, name, invite_code, joined_count, created_at) VALUES (%s, %s, %s, %s, %s)
                   ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, invite_code = EXCLUDED.invite_code,
                       joined_count = EXCLUDED.joined_count""",
                (wg["id"], wg["name"], wg["invite_code"], wg["joined_count"], wg["created_at"]))
            conn.execute("DELETE FROM wg_agreement_rules WHERE wg_id = %s", (wg["id"],))
            for pos, rule in enumerate(wg["agreement"]["rules"]):
                conn.execute("INSERT INTO wg_agreement_rules (wg_id, position, text, habit_code) VALUES (%s, %s, %s, %s)",
                             (wg["id"], pos, rule["text"], rule.get("habit_code")))
            conn.execute("DELETE FROM wg_agreement_signatures WHERE wg_id = %s", (wg["id"],))
            for pos, uid in enumerate(wg["agreement"]["signed_by"]):
                conn.execute("INSERT INTO wg_agreement_signatures (wg_id, user_id, position) VALUES (%s, %s, %s)",
                             (wg["id"], uid, pos))
            for month, ch in wg["challenges"].items():
                conn.execute("""INSERT INTO wg_challenges (wg_id, month, habit_code, goal) VALUES (%s, %s, %s, %s)
                                ON CONFLICT (wg_id, month) DO NOTHING""",  # a month's challenge never changes
                             (wg["id"], month, ch["habit_code"], ch["goal"]))

    def delete_wg(self, wg_id):
        self._exec("DELETE FROM wgs WHERE id = %s", (wg_id,))

    def get_membership(self, user_id):
        return self._one("SELECT user_id, wg_id, joined_at, seq, avatar_color FROM wg_members WHERE user_id = %s",
                         (user_id,))

    def add_member(self, user_id, membership):
        self._exec("""INSERT INTO wg_members (user_id, wg_id, joined_at, seq, avatar_color)
                      VALUES (%s, %s, %s, %s, %s)""",
                   (user_id, membership["wg_id"], membership["joined_at"], membership["seq"],
                    membership["avatar_color"]))

    def remove_member(self, user_id):
        self._exec("DELETE FROM wg_members WHERE user_id = %s", (user_id,))

    def list_members(self, wg_id):
        return self._all("SELECT user_id, wg_id, joined_at, seq, avatar_color FROM wg_members WHERE wg_id = %s "
                         "ORDER BY joined_at, seq", (wg_id,))

    # ---- grid ----------------------------------------------------------------
    def save_grid_day(self, day):
        with self._pool.connection() as conn, conn.transaction():
            conn.execute(
                """INSERT INTO grid_days (date, kind, source, generated_at, is_stale) VALUES (%s, %s, %s, %s, %s)
                   ON CONFLICT (date) DO UPDATE SET kind = EXCLUDED.kind, source = EXCLUDED.source,
                       generated_at = EXCLUDED.generated_at, is_stale = EXCLUDED.is_stale""",
                (day["date"], day["kind"], day["source"], day.get("generated_at"), day.get("is_stale", False)))
            conn.execute("DELETE FROM grid_hours WHERE date = %s", (day["date"],))
            for hour, grams in enumerate(day["grams_per_kwh"]):
                conn.execute("INSERT INTO grid_hours (date, hour, grams_per_kwh) VALUES (%s, %s, %s)",
                             (day["date"], hour, grams))
            conn.execute("DELETE FROM green_windows WHERE date = %s", (day["date"],))
            for w in day["windows"]:
                conn.execute(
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
        row = self._one("SELECT value FROM app_meta WHERE key = %s", (key,))
        return row["value"] if row else None

    def set_meta(self, key, value):
        self._exec("""INSERT INTO app_meta (key, value) VALUES (%s, %s)
                      ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value""", (key, Jsonb(value)))

    # ---- adherence -----------------------------------------------------------
    def get_adherence(self, user_id):
        rows = self._all("SELECT code, status, prompt_action, rolling_2wk_rate, weeks_tracked, computed_at "
                         "FROM adherence WHERE user_id = %s", (user_id,))
        return {r.pop("code"): r for r in rows}

    def save_adherence(self, user_id, code, record):
        self._exec(
            """INSERT INTO adherence (user_id, code, status, prompt_action, rolling_2wk_rate, weeks_tracked, computed_at)
               VALUES (%s, %s, %s, %s, %s, %s, %s)
               ON CONFLICT (user_id, code) DO UPDATE SET status = EXCLUDED.status,
                   prompt_action = EXCLUDED.prompt_action, rolling_2wk_rate = EXCLUDED.rolling_2wk_rate,
                   weeks_tracked = EXCLUDED.weeks_tracked, computed_at = EXCLUDED.computed_at""",
            (user_id, code, record.get("status"), record.get("prompt_action"), record.get("rolling_2wk_rate"),
             record.get("weeks_tracked"), record["computed_at"]))

    # ---- metrics -------------------------------------------------------------
    def record_metric(self, record):
        with self._metrics_lock:
            self._metrics.append(dict(record))

    def list_metrics(self):
        with self._metrics_lock:
            return list(self._metrics)
