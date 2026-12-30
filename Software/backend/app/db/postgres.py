"""PostgreSQL (Neon) implementation of the Repository interface.

Schema: db/migrations/001_init.sql plus 002_backend_additions.sql. The API connects as
app_api, which reads and writes data but cannot change tables. Records going in and
out are the same plain dicts the in-memory store uses (dates and times as ISO
strings, ids as strings), so services and routers do not know which store they use.

Mapping onto the Neon schema:

* profiles.answers (jsonb)        - all questionnaire answers except postcode_region
* refresh_tokens.revoked_at       - "revoked" is revoked_at IS NOT NULL
* habit_rankings                  - R's recommendations, one row per habit (rank = order)
* wg_agreements.rules (jsonb)     - one agreement per WG; signatures in signing order
* wg_challenges                   - one per WG and month ("2026-11" <-> 2026-11-01)
* grid_intensity                  - one row per hour; green_windows holds R's windows
* api_metrics                     - request metrics, written in batches (never per request)

Sustainability: the connection pool keeps no idle connection for more than a minute
and opens none at start-up, so Neon can suspend the database when nobody uses the app.
"""

from __future__ import annotations

import calendar
import threading
import time
import uuid
from datetime import date, datetime, timedelta, timezone
from decimal import Decimal
from typing import Any, Iterable

from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool

from .. import catalogue
from ..config import BERLIN, DatabaseSettings
from ..repository import Record, Repository
from . import CONNECT_KWARGS

PROFILE_FIELDS = [
    "household_size", "flat_size", "yearly_kwh", "hot_water", "shower_duration", "heating", "appliances",
    "laundry_loads_per_week", "dishwasher_runs_per_week", "home_slots", "washer_has_delay_timer",
    "focus_areas", "nudge_frequency", "created_on",
]


# ---- value conversion ----------------------------------------------------------------------
def _uuid(value: Any) -> str | None:
    """A valid UUID string, or None (ids from tokens or URLs are never trusted)."""
    try:
        return str(uuid.UUID(str(value)))
    except (ValueError, TypeError, AttributeError):
        return None


def _ts(value: str | None) -> datetime | None:
    """ISO string -> aware datetime (a naive value is read as Europe/Berlin)."""
    if value is None:
        return None
    dt = datetime.fromisoformat(value)
    return dt if dt.tzinfo else dt.replace(tzinfo=BERLIN)


def _num(value: Any) -> Any:
    if isinstance(value, Decimal):
        f = float(value)
        return int(f) if f.is_integer() else f
    return value


def _out(value: Any) -> Any:
    if value is None:
        return None
    if isinstance(value, datetime):
        return value.astimezone(BERLIN).isoformat()
    if isinstance(value, date):
        return value.isoformat()
    if isinstance(value, uuid.UUID):
        return str(value)
    return _num(value)


def _row(row: dict | None) -> Record | None:
    return {k: _out(v) for k, v in row.items()} if row is not None else None


def _month_start(month: str) -> date:
    return date.fromisoformat(f"{month}-01")


class PostgresRepository(Repository):
    METRIC_FLUSH_ROWS = 200          # write request metrics in batches ...
    METRIC_FLUSH_SECONDS = 60        # ... at least once a minute
    METRIC_RETENTION_DAYS = 30       # TECH_STACK_AND_SUSTAINABILITY.md §3.6
    METRIC_READ_LIMIT = 5000         # newest rows used for the Green software screen

    def __init__(self, db: DatabaseSettings, *, max_size: int = 5) -> None:
        # No connection is opened here: the first request connects.
        self._pool = ConnectionPool(
            db.url, min_size=0, max_size=max_size, max_idle=60, open=False, timeout=15,
            kwargs={**CONNECT_KWARGS, "row_factory": dict_row}, check=ConnectionPool.check_connection,
        )
        self._open_lock = threading.Lock()
        self._opened = False
        self._metrics_lock = threading.Lock()
        self._pending_metrics: list[tuple] = []
        self._last_flush = time.monotonic()
        self._last_purge = 0.0

    # ---- connections ---------------------------------------------------------------------
    def _conn(self):
        if not self._opened:
            with self._open_lock:
                if not self._opened:
                    self._pool.open(wait=False)
                    self._opened = True
        return self._pool.connection()  # commits on success, rolls back on error

    def close(self) -> None:
        self.flush_metrics()
        if self._opened:
            self._pool.close()
            self._opened = False

    def _one(self, sql: str, params: tuple | dict = ()) -> Record | None:
        with self._conn() as conn:
            return _row(conn.execute(sql, params).fetchone())

    def _all(self, sql: str, params: tuple | dict = ()) -> list[Record]:
        with self._conn() as conn:
            return [_row(r) for r in conn.execute(sql, params).fetchall()]

    def _exec(self, sql: str, params: tuple | dict = ()) -> int:
        with self._conn() as conn:
            return conn.execute(sql, params).rowcount

    # ---- users ---------------------------------------------------------------------------
    def add_user(self, user):
        self._exec(
            """INSERT INTO users (id, name, email, password_hash, created_at, terms_version, consent_at)
               VALUES (%s, %s, %s, %s, %s, %s, %s)
               ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, email = EXCLUDED.email,
                   password_hash = EXCLUDED.password_hash, terms_version = EXCLUDED.terms_version,
                   consent_at = EXCLUDED.consent_at""",
            (user["id"], user["name"], user["email"], user["password_hash"], _ts(user["created_at"]),
             user["terms_version"], _ts(user["consent_at"])))

    _USER_COLS = "id, name, email, password_hash, created_at, terms_version, consent_at"

    def get_user(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return None
        return self._one(f"SELECT {self._USER_COLS} FROM users WHERE id = %s AND deleted_at IS NULL", (uid,))

    def get_user_by_email(self, email):
        return self._one(f"SELECT {self._USER_COLS} FROM users WHERE lower(email) = lower(%s) AND deleted_at IS NULL",
                         (email.strip(),))

    def update_user(self, user):
        self.add_user(user)

    def delete_user_data(self, user_id):
        uid = _uuid(user_id)
        if uid:  # every personal table cascades from users
            self._exec("DELETE FROM users WHERE id = %s", (uid,))

    def list_user_ids(self):
        return [r["id"] for r in self._all("SELECT id FROM users WHERE deleted_at IS NULL ORDER BY created_at")]

    # ---- refresh tokens ------------------------------------------------------------------
    def add_refresh_token(self, token_hash, record):
        self._exec("""INSERT INTO refresh_tokens (user_id, token_hash, expires_at, revoked_at)
                      VALUES (%s, %s, %s, CASE WHEN %s THEN now() END)""",
                   (record["user_id"], token_hash, _ts(record["expires_at"]), bool(record["revoked"])))

    def get_refresh_token(self, token_hash):
        row = self._one("SELECT user_id, expires_at, revoked_at IS NOT NULL AS revoked FROM refresh_tokens "
                        "WHERE token_hash = %s", (token_hash,))
        if row:
            row["expires_at"] = datetime.fromisoformat(row["expires_at"]).astimezone(timezone.utc).isoformat()
        return row

    def revoke_refresh_token(self, token_hash):
        self._exec("UPDATE refresh_tokens SET revoked_at = now() WHERE token_hash = %s AND revoked_at IS NULL",
                   (token_hash,))

    def revoke_user_tokens(self, user_id):
        uid = _uuid(user_id)
        if uid:
            self._exec("UPDATE refresh_tokens SET revoked_at = now() WHERE user_id = %s AND revoked_at IS NULL",
                       (uid,))

    # ---- settings and consent ------------------------------------------------------------
    def get_settings(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return None
        return self._one("SELECT share_progress_with_wg, improve_recommendations, reminders FROM settings "
                         "WHERE user_id = %s", (uid,))

    def save_settings(self, user_id, settings):
        self._exec(
            """INSERT INTO settings (user_id, share_progress_with_wg, improve_recommendations, reminders, updated_at)
               VALUES (%s, %s, %s, %s, now())
               ON CONFLICT (user_id) DO UPDATE SET share_progress_with_wg = EXCLUDED.share_progress_with_wg,
                   improve_recommendations = EXCLUDED.improve_recommendations, reminders = EXCLUDED.reminders,
                   updated_at = now()""",
            (user_id, settings["share_progress_with_wg"], settings["improve_recommendations"], settings["reminders"]))

    def add_consent(self, record):
        self._exec("INSERT INTO consent_log (user_id, kind, value, at) VALUES (%s, %s, %s, %s)",
                   (record["user_id"], record["kind"], Jsonb(record["value"]), _ts(record["at"])))

    def list_consents(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return []
        return self._all("SELECT user_id, kind, value, at FROM consent_log WHERE user_id = %s ORDER BY id", (uid,))

    # ---- profile / recommendations --------------------------------------------------------
    def get_profile(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return None
        row = self._one("SELECT answers, postcode_region, updated_at FROM profiles WHERE user_id = %s", (uid,))
        if row is None:
            return None
        profile = {k: row["answers"].get(k) for k in PROFILE_FIELDS}
        profile["postcode_region"] = row["postcode_region"]
        profile["updated_at"] = row["updated_at"]
        return profile

    def save_profile(self, user_id, profile):
        answers = {k: profile.get(k) for k in PROFILE_FIELDS}
        self._exec(
            """INSERT INTO profiles (user_id, answers, postcode_region, updated_at) VALUES (%s, %s, %s, %s)
               ON CONFLICT (user_id) DO UPDATE SET answers = EXCLUDED.answers,
                   postcode_region = EXCLUDED.postcode_region, updated_at = EXCLUDED.updated_at""",
            (user_id, Jsonb(answers), profile.get("postcode_region"),
             _ts(profile.get("updated_at")) or datetime.now(timezone.utc)))

    def get_recommendations(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return None
        rows = self._all(
            """SELECT code, utility_score, co2_kg_per_year, reason_codes, model_version, forecast_source,
                      is_fallback, generated_at
               FROM habit_rankings WHERE user_id = %s ORDER BY rank""", (uid,))
        if not rows:
            return None
        head = rows[0]
        return {
            "model_source": head["model_version"], "forecast_source": head["forecast_source"],
            "fallback": head["is_fallback"], "computed_at": head["generated_at"],
            "items": [{"code": r["code"], "relevance": r["utility_score"], "co2_kg_per_year": r["co2_kg_per_year"],
                       "why_this": (r["reason_codes"] or [None])[0]} for r in rows],
        }

    def save_recommendations(self, user_id, rec):
        model = rec.get("model_source") or ("rule_based_fallback" if rec.get("fallback") else "unknown")
        with self._conn() as conn, conn.transaction():
            conn.execute("DELETE FROM habit_rankings WHERE user_id = %s", (user_id,))
            for rank, item in enumerate(rec["items"], start=1):
                conn.execute(
                    """INSERT INTO habit_rankings (user_id, code, rank, utility_score, reason_codes, model_version,
                                                   generated_at, co2_kg_per_year, forecast_source, is_fallback)
                       VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                    (user_id, item["code"], rank, item.get("relevance"),
                     [item["why_this"]] if item.get("why_this") else [], model, _ts(rec["computed_at"]),
                     item.get("co2_kg_per_year"), rec.get("forecast_source"), bool(rec.get("fallback"))))

    # ---- habit statuses ------------------------------------------------------------------
    def get_user_habits(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return {}
        rows = self._all("SELECT code, status, started_on, dismissed_until, co2_kg_per_year FROM user_habits "
                         "WHERE user_id = %s", (uid,))
        return {r.pop("code"): r for r in rows}

    def save_user_habit(self, user_id, code, record):
        self._exec(
            """INSERT INTO user_habits (user_id, code, status, started_on, dismissed_until, co2_kg_per_year, updated_at)
               VALUES (%s, %s, %s, %s, %s, %s, now())
               ON CONFLICT (user_id, code) DO UPDATE SET status = EXCLUDED.status, started_on = EXCLUDED.started_on,
                   dismissed_until = EXCLUDED.dismissed_until, co2_kg_per_year = EXCLUDED.co2_kg_per_year,
                   updated_at = now()""",
            (user_id, code, record["status"], record.get("started_on"), record.get("dismissed_until"),
             record.get("co2_kg_per_year")))

    # ---- check-ins -----------------------------------------------------------------------
    def upsert_check_in(self, record):
        self._exec(
            """INSERT INTO check_ins (user_id, code, date, occurred_at, state, co2_saved_kg)
               VALUES (%s, %s, %s, COALESCE(%s, now()), %s, %s)
               ON CONFLICT (user_id, code, date) DO UPDATE SET occurred_at = EXCLUDED.occurred_at,
                   state = EXCLUDED.state, co2_saved_kg = EXCLUDED.co2_saved_kg""",
            (record["user_id"], record["code"], record["date"], _ts(record.get("occurred_at")), record["state"],
             record.get("co2_saved_kg")))

    def delete_check_in(self, user_id, code, date_):
        uid = _uuid(user_id)
        if uid is None:
            return False
        return self._exec("DELETE FROM check_ins WHERE user_id = %s AND code = %s AND date = %s",
                          (uid, code, date_)) > 0

    def list_check_ins(self, user_ids: Iterable[str], code=None, start=None, end=None):
        ids = [u for u in (_uuid(x) for x in user_ids) if u]
        if not ids:
            return []
        sql = ("SELECT user_id, code, date, occurred_at, state, co2_saved_kg FROM check_ins "
               "WHERE user_id = ANY(%s::uuid[])")
        params: list = [ids]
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

    # ---- quick wins (the API keeps the local date; stored as Berlin midnight) ------------
    def get_quick_wins(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return {}
        return {r["code"]: datetime.fromisoformat(r["done_at"]).astimezone(BERLIN).date().isoformat()
                for r in self._all("SELECT code, done_at FROM quick_wins WHERE user_id = %s", (uid,))}

    def set_quick_win(self, user_id, code, done_at):
        if done_at is None:
            self._exec("DELETE FROM quick_wins WHERE user_id = %s AND code = %s", (user_id, code))
            return
        day = date.fromisoformat(done_at[:10])
        self._exec("""INSERT INTO quick_wins (user_id, code, done_at) VALUES (%s, %s, %s)
                      ON CONFLICT (user_id, code) DO UPDATE SET done_at = EXCLUDED.done_at""",
                   (user_id, code, datetime(day.year, day.month, day.day, tzinfo=BERLIN)))

    # ---- WGs -----------------------------------------------------------------------------
    def _load_wg(self, row: Record | None) -> Record | None:
        if row is None:
            return None
        wg_id = row["id"]
        agreement = self._one("SELECT id, rules FROM wg_agreements WHERE wg_id = %s", (wg_id,))
        signed = []
        if agreement:
            signed = [r["user_id"] for r in self._all(
                "SELECT user_id FROM wg_agreement_signatures WHERE agreement_id = %s ORDER BY signed_at, user_id",
                (agreement["id"],))]
        challenges = {
            r["month"][:7]: {"habit_code": r["habit_code"], "goal": r["goal"]}
            for r in self._all("SELECT month, habit_code, goal FROM wg_challenges WHERE wg_id = %s", (wg_id,))
        }
        return {"id": wg_id, "name": row["name"], "invite_code": row["invite_code"],
                "joined_count": row["joined_count"], "created_at": row["created_at"],
                "agreement": {"rules": agreement["rules"] if agreement else [], "signed_by": signed},
                "challenges": challenges}

    _WG_COLS = "id, name, invite_code, joined_count, created_at"

    def add_wg(self, wg):
        self.update_wg(wg)

    def get_wg(self, wg_id):
        wid = _uuid(wg_id)
        if wid is None:
            return None
        return self._load_wg(self._one(f"SELECT {self._WG_COLS} FROM wgs WHERE id = %s AND closed_at IS NULL", (wid,)))

    def get_wg_by_invite(self, invite_code):
        return self._load_wg(self._one(
            f"SELECT {self._WG_COLS} FROM wgs WHERE invite_code = %s AND closed_at IS NULL",
            (invite_code.strip().upper(),)))

    def update_wg(self, wg):
        with self._conn() as conn, conn.transaction():
            conn.execute(
                """INSERT INTO wgs (id, name, invite_code, joined_count, created_at) VALUES (%s, %s, %s, %s, %s)
                   ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, invite_code = EXCLUDED.invite_code,
                       joined_count = EXCLUDED.joined_count""",
                (wg["id"], wg["name"], wg["invite_code"], wg["joined_count"], _ts(wg["created_at"])))
            agreement_id = conn.execute(
                """INSERT INTO wg_agreements (wg_id, rules, updated_at) VALUES (%s, %s, now())
                   ON CONFLICT (wg_id) DO UPDATE SET rules = EXCLUDED.rules,
                       updated_at = CASE WHEN wg_agreements.rules = EXCLUDED.rules THEN wg_agreements.updated_at
                                         ELSE now() END
                   RETURNING id""",
                (wg["id"], Jsonb(wg["agreement"]["rules"]))).fetchone()["id"]
            signed = [u for u in (_uuid(x) for x in wg["agreement"]["signed_by"]) if u]
            conn.execute("DELETE FROM wg_agreement_signatures WHERE agreement_id = %s AND NOT (user_id = ANY(%s::uuid[]))",
                         (agreement_id, signed))
            for uid in signed:  # clock_timestamp() keeps the signing order inside one transaction
                conn.execute("""INSERT INTO wg_agreement_signatures (agreement_id, user_id, signed_at)
                                VALUES (%s, %s, clock_timestamp()) ON CONFLICT DO NOTHING""", (agreement_id, uid))
            for month, ch in wg["challenges"].items():  # fixed for the month once created
                start = _month_start(month)
                habit = catalogue.get(ch["habit_code"]) or {}
                conn.execute(
                    """INSERT INTO wg_challenges (wg_id, month, habit_code, title, goal, ends_on)
                       VALUES (%s, %s, %s, %s, %s, %s) ON CONFLICT (wg_id, month) DO NOTHING""",
                    (wg["id"], start, ch["habit_code"], f"{ch['goal']} {habit.get('metric') or ch['habit_code']}",
                     ch["goal"], start.replace(day=calendar.monthrange(start.year, start.month)[1])))

    def delete_wg(self, wg_id):
        wid = _uuid(wg_id)
        if wid:
            self._exec("DELETE FROM wgs WHERE id = %s", (wid,))

    _MEMBER_COLS = "user_id, wg_id, joined_at, seq, avatar_color"

    def get_membership(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return None
        return self._one(f"SELECT {self._MEMBER_COLS} FROM wg_members WHERE user_id = %s", (uid,))

    def add_member(self, user_id, membership):
        self._exec("""INSERT INTO wg_members (user_id, wg_id, joined_at, seq, avatar_color)
                      VALUES (%s, %s, %s, %s, %s)""",
                   (user_id, membership["wg_id"], _ts(membership["joined_at"]), membership["seq"],
                    membership["avatar_color"]))

    def remove_member(self, user_id):
        uid = _uuid(user_id)
        if uid:
            self._exec("DELETE FROM wg_members WHERE user_id = %s", (uid,))

    def list_members(self, wg_id):
        wid = _uuid(wg_id)
        if wid is None:
            return []
        return self._all(f"SELECT {self._MEMBER_COLS} FROM wg_members WHERE wg_id = %s ORDER BY joined_at, seq",
                         (wid,))

    # ---- grid ----------------------------------------------------------------------------
    def save_grid_day(self, day):
        """Replace the day's rows of this kind; rows of the other kind (e.g. R's actuals) stay."""
        with self._conn() as conn, conn.transaction():
            conn.execute("DELETE FROM grid_intensity WHERE date = %s AND kind = %s", (day["date"], day["kind"]))
            with conn.cursor() as cur:
                cur.executemany(
                    """INSERT INTO grid_intensity (date, hour, grams_per_kwh, kind, source, generated_at, is_stale)
                       VALUES (%s, %s, %s, %s, %s, COALESCE(%s, now()), %s)""",
                    [(day["date"], hour, grams, day["kind"], day["source"], _ts(day.get("generated_at")),
                      bool(day.get("is_stale"))) for hour, grams in enumerate(day["grams_per_kwh"])
                     if grams is not None])
            conn.execute("DELETE FROM green_windows WHERE date = %s", (day["date"],))
            for w in day["windows"]:
                conn.execute(
                    """INSERT INTO green_windows (date, window_id, start_hour, end_hour, mean_grams_per_kwh, grid_status)
                       VALUES (%s, %s, %s, %s, %s, %s)""",
                    (day["date"], int(w["id"]), w["start_hour"], w["end_hour"], w["mean_grams_per_kwh"],
                     w.get("grid_status")))

    def get_grid_day(self, date_):
        rows = self._all("SELECT hour, grams_per_kwh, kind, source, generated_at, is_stale FROM grid_intensity "
                         "WHERE date = %s ORDER BY hour, kind", (date_,))
        if not rows:
            return None
        grams: list = [None] * 24
        kinds: list = [None] * 24
        for r in rows:  # an actual value wins over a forecast for the same hour
            if kinds[r["hour"]] != "actual":
                grams[r["hour"]], kinds[r["hour"]] = r["grams_per_kwh"], r["kind"]
        used = {k for k in kinds if k}
        newest = max(rows, key=lambda r: r["generated_at"])
        return {
            "date": date_, "kind": used.pop() if len(used) == 1 else "mixed", "source": newest["source"],
            "generated_at": newest["generated_at"], "is_stale": any(r["is_stale"] for r in rows),
            "grams_per_kwh": grams,
            "windows": [
                {"id": r["window_id"], "start_hour": r["start_hour"], "end_hour": r["end_hour"],
                 "mean_grams_per_kwh": r["mean_grams_per_kwh"], "grid_status": r["grid_status"]}
                for r in self._all("SELECT window_id, start_hour, end_hour, mean_grams_per_kwh, grid_status "
                                   "FROM green_windows WHERE date = %s ORDER BY mean_grams_per_kwh, window_id",
                                   (date_,))
            ],
        }

    def get_meta(self, key):
        row = self._one("SELECT value FROM app_meta WHERE key = %s", (key,))
        return row["value"] if row else None

    def set_meta(self, key, value):
        self._exec("""INSERT INTO app_meta (key, value, updated_at) VALUES (%s, %s, now())
                      ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()""",
                   (key, Jsonb(value)))

    # ---- adherence -----------------------------------------------------------------------
    def get_adherence(self, user_id):
        uid = _uuid(user_id)
        if uid is None:
            return {}
        rows = self._all("SELECT code, status, prompt_action, rolling_2wk_rate, weeks_tracked, computed_at "
                         "FROM habit_adherence WHERE user_id = %s", (uid,))
        return {r.pop("code"): r for r in rows}

    def save_adherence(self, user_id, code, record):
        uid = _uuid(user_id)
        if uid is None or catalogue.get(code) is None:
            return
        self._exec(
            """INSERT INTO habit_adherence (user_id, code, status, prompt_action, rolling_2wk_rate, weeks_tracked,
                                            computed_at)
               VALUES (%s, %s, %s, %s, %s, %s, %s)
               ON CONFLICT (user_id, code) DO UPDATE SET status = EXCLUDED.status,
                   prompt_action = EXCLUDED.prompt_action, rolling_2wk_rate = EXCLUDED.rolling_2wk_rate,
                   weeks_tracked = EXCLUDED.weeks_tracked, computed_at = EXCLUDED.computed_at""",
            (uid, code, record.get("status"), record.get("prompt_action"), record.get("rolling_2wk_rate"),
             record.get("weeks_tracked"), _ts(record["computed_at"])))

    # ---- request metrics (green software screen) -----------------------------------------
    def record_metric(self, record):
        row = (record["route"], record["status"], round(record["cpu_ms"], 3), record["bytes"])
        with self._metrics_lock:
            self._pending_metrics.append(row)
            due = (len(self._pending_metrics) >= self.METRIC_FLUSH_ROWS
                   or time.monotonic() - self._last_flush >= self.METRIC_FLUSH_SECONDS)
        if due:
            self.flush_metrics()

    def flush_metrics(self) -> None:
        """Write buffered metrics in one batch and, once a day, delete rows past the retention period."""
        with self._metrics_lock:
            rows, self._pending_metrics = self._pending_metrics, []
            self._last_flush = time.monotonic()
            purge = time.monotonic() - self._last_purge >= 24 * 3600
            if purge:
                self._last_purge = time.monotonic()
        if not rows and not purge:
            return
        try:
            with self._conn() as conn, conn.transaction():
                if rows:
                    with conn.cursor() as cur:
                        cur.executemany("INSERT INTO api_metrics (route, status_code, cpu_time_ms, response_bytes) "
                                        "VALUES (%s, %s, %s, %s)", rows)
                if purge:
                    conn.execute("DELETE FROM api_metrics WHERE recorded_at < now() - %s",
                                 (timedelta(days=self.METRIC_RETENTION_DAYS),))
        except Exception:  # metrics must never break a request; keep them for the next try
            with self._metrics_lock:
                self._pending_metrics[:0] = rows

    def list_metrics(self):
        self.flush_metrics()
        rows = self._all("SELECT route, status_code, cpu_time_ms, response_bytes FROM api_metrics "
                         "ORDER BY id DESC LIMIT %s", (self.METRIC_READ_LIMIT,))
        return [{"route": r["route"], "status": r["status_code"], "cpu_ms": float(r["cpu_time_ms"] or 0),
                 "bytes": r["response_bytes"] or 0} for r in rows]
