# Home Energy Coach — PostgreSQL Database (Neon)

**Engine:** PostgreSQL 17 on [Neon](https://neon.tech) (project region `eu-central-1`, Frankfurt), pooled endpoint · schema in [`db/migrations/`](db/migrations/)
**Code:** [`app/db/postgres.py`](app/db/postgres.py) (`PostgresRepository`, driver psycopg 3 with a small connection pool), [`app/db/__init__.py`](app/db/__init__.py) (migrations, catalogue seed, `python -m app.db check|setup|seed`); connection string in `config.ini`
**Follows:** `API_REQUIREMENTS.md` section 3 (data placement and privacy) and section 7 (minimal schema)

## Roles

| Role | Used by | May do |
|---|---|---|
| `neondb_owner` | You, once, for `python -m app.db setup` | Owns the tables; runs the migrations |
| `app_api` | The FastAPI backend (`[database] url` in `Software/backend/config.ini`) | Read and write data in every table; **cannot** create, change or drop tables |
| `r_batch` | The R nightly batch (`HEC_DATABASE_URL` in `Software/r_analysis/.env`) | Read the model inputs (habits, profiles, settings, user habits, check-ins, quick wins — **not** users, so no names, emails or password hashes); read and write its outputs (grid intensity, green windows, rankings, impact, adherence) |

The permissions are in [`003_grants.sql`](db/migrations/003_grants.sql). Connection strings contain passwords: they
belong only in `config.ini` and `Software/r_analysis/.env`, which Git ignores.

## Migrations

| File | What it does |
|---|---|
| [`001_init.sql`](db/migrations/001_init.sql) | The 18-table schema (accounts, settings, profiles, habits, plan, check-ins, quick wins, WG, grid, R outputs, API metrics) |
| [`002_backend_additions.sql`](db/migrations/002_backend_additions.sql) | What the API needs on top of 001, without changing 001: consent history, R's CO₂ estimates per user, R's green windows, per-habit adherence, job bookkeeping, WG colour order; `effort`/`impact` nullable |
| [`003_grants.sql`](db/migrations/003_grants.sql) | Permissions of `app_api` and `r_batch` (safe to run again) |

`python -m app.db setup "<owner url>"` runs the ones that have not run yet (001 is detected by the `users` table,
002 by `consent_log`), runs 003, and seeds the habit catalogue. To change the schema later, add `004_….sql`, add it
to `MIGRATIONS` in `app/db/__init__.py`, and run `setup` again.

## Design rules

- **Only what the server needs.** Name, email and password hash for the account. Questionnaire answers are linked to a random UUID. The postcode is cut to its first 2 digits (`profiles.postcode_region`); the full postcode is never stored. No location, contacts or microphone data.
- **Delete means delete.** Every personal table references `users(id)` with `ON DELETE CASCADE`, so `DELETE /v1/me` removes all of a person's rows in one statement. When the last member leaves a WG, the WG and its agreement and challenges are deleted too.
- **R results are stored, not computed per request.** Rankings, adherence, green windows and the CO₂ forecast come from R and are stored, so every API read is a simple indexed query (green-software rule).
- **Constraints in the database.** Enums (habit category, habit status, check-in state, intensity kind), ranges, the invite-code format (`WORD-NN`), one WG per user, one check-in per user/habit/day and unique emails (ignoring case) are enforced by the database, not only by the API.
- **Times are `timestamptz`**; the API converts them to Europe/Berlin. Dates (`check_ins.date`, `grid_intensity.date`) are Berlin calendar dates.
- **Secrets are never stored in clear text.** Passwords are Argon2id hashes; refresh tokens are stored as SHA-256 hashes.

## Tables

```
users ─┬─ refresh_tokens            habits (catalogue, seeded from app/data/habits.json)
       ├─ settings                    ▲ code
       ├─ consent_log                 │
       ├─ profiles                    │
       ├─ habit_rankings ─────────────┤
       ├─ user_habits ────────────────┤
       ├─ check_ins ──────────────────┤
       ├─ quick_wins ─────────────────┤
       ├─ habit_adherence ────────────┘
       ├─ user_impact
       ├─ wg_members ──── wgs ─┬─ wg_agreements ── wg_agreement_signatures ── users
       │                       └─ wg_challenges
grid_intensity    green_windows    api_metrics    app_meta    login_attempts
```

| Table | Key | Holds | Written by |
|---|---|---|---|
| `habits` | `code` | Catalogue H01–H22: title, category, topic, effort, impact, quick-win flag | `python -m app.db setup` / `seed` from `app/data/habits.json` |
| `users` | `id` (uuid) | Name, email (unique ignoring case), Argon2id hash, terms version, consent time | `POST /auth/register` |
| `refresh_tokens` | `id`; `token_hash` unique | SHA-256 of each refresh token, expiry, `revoked_at` | Login, refresh, logout |
| `login_attempts` | `id` | Reserved for a database-backed login rate limit (the API currently limits in memory) | — |
| `settings` | `user_id` | `share_progress_with_wg`, `improve_recommendations`, `reminders` | `PUT /me/settings`, `PUT /me/profile` |
| `consent_log` | `id` | Every terms acceptance and every change of `improve_recommendations` | Register, settings |
| `profiles` | `user_id` | Questionnaire answers O1–O6 as JSON (`answers`), `postcode_region` | `PUT /me/profile` |
| `habit_rankings` | `user_id, code` | Latest ranking per user: rank, R's score, CO₂ estimate (kg/year), explanation, model, fallback flag | Profile save, nightly job |
| `user_habits` | `user_id, code` | Plan status (`active` / `dismissed`), start date, dismissed-until, R's CO₂ estimate at start | Start / dismiss |
| `check_ins` | `user_id, code, date` | Time, state (`done` / `partial`) and CO₂ saved | `PUT /me/habits/{code}/check-ins/{date}` |
| `quick_wins` | `user_id, code` | When a one-time action was done | `PUT /me/quick-wins/{code}` |
| `habit_adherence` | `user_id, code` | R's adherence status, prompt action, rolling 2-week rate | Nightly job |
| `user_impact` | `user_id, period_start` | Adherence and savings per user and period | R batch (planned) |
| `wgs` | `id` | Name, invite code (unique among open WGs), join counter for avatar colours | `/wgs` endpoints |
| `wg_members` | `wg_id, user_id`; `user_id` unique | Membership, join time, avatar colour | Join, leave |
| `wg_agreements` | `id`; `wg_id` unique | The WG's agreement rules as JSON | `PUT /wgs/current/agreement` |
| `wg_agreement_signatures` | `agreement_id, user_id` | Who signed, when (in order) | `POST /wgs/current/agreement/sign` |
| `wg_challenges` | `id`; `wg_id, month` unique | The month's challenge habit, title, goal, end date (fixed once created) | First WG view in a month |
| `grid_intensity` | `date, hour, kind` | CO₂ intensity per hour (g/kWh), `forecast` or `actual`, stale flag | Grid job (from R); R batch |
| `green_windows` | `date, window_id` | R's 3-hour green windows with mean intensity | Grid job; R batch |
| `api_metrics` | `id` | CPU time and response size per request (route template, no user ID) | API, in batches; kept 30 days |
| `app_meta` | `key` | Small JSON state: `grid_updated_at`, last nightly job report | Jobs |

## Connection and footprint

- The API reads one connection string from `[database] url` in `config.ini` (or `HEC_DATABASE_URL`). Use Neon's
  **pooled** string (host contains `-pooler`); the driver disables server-side prepared statements for it.
- The connection pool opens nothing at start-up and closes connections that have been idle for 60 seconds, so Neon
  can **suspend the database (scale to zero) after 5 minutes without traffic**. The first request after a pause
  takes a little longer while Neon wakes up.
- Request metrics are buffered and written in one batch (200 rows or once a minute, and at shutdown), never one
  `INSERT` per request.
- `python -m app.db check` connects as `app_api` and lists any missing table.

## Useful queries

```sql
-- Check-ins in green hours vs outside, per habit
SELECT code, state, count(*) FROM check_ins GROUP BY code, state ORDER BY code;

-- Users who allow their data to be used for model training (section 3)
SELECT s.user_id FROM settings s WHERE s.improve_recommendations;

-- Today's green windows
SELECT * FROM green_windows WHERE date = (now() AT TIME ZONE 'Europe/Berlin')::date ORDER BY mean_grams_per_kwh;

-- Median API cost per route over the last 7 days (green software screen, sprint reports)
SELECT route, percentile_cont(0.5) WITHIN GROUP (ORDER BY cpu_time_ms) AS median_cpu_ms,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY response_bytes) AS median_bytes, count(*)
FROM api_metrics WHERE recorded_at > now() - interval '7 days' GROUP BY route ORDER BY count(*) DESC;
```

## For the R service

R connects as `r_batch` (`DBI` + `RPostgres`, connection string in `Software/r_analysis/.env`, which Git ignores):

```r
readRenviron("Software/r_analysis/.env")
# libpq accepts the whole connection string as dbname
con <- DBI::dbConnect(RPostgres::Postgres(), dbname = Sys.getenv("HEC_DATABASE_URL"))
```

Training queries must exclude users whose `settings.improve_recommendations` is `false` (`API_REQUIREMENTS.md`
section 3); their own plan is still computed from their data. Today the backend still talks to R over HTTP, and R
does not write to the database yet.
