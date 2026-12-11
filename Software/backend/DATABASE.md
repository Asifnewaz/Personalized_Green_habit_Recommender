# Home Energy Coach — MySQL Database

**Engine:** MySQL / MariaDB (tested with MariaDB 10.4 from XAMPP; MySQL 8.0.16+ also works) · one database (`hec`, collation `utf8mb4_unicode_ci`) · schema in [`database_backup/hec_backup.sql`](../../database_backup/hec_backup.sql)
**Code:** [`app/db/mysql.py`](app/db/mysql.py) (`MySQLRepository`, driver PyMySQL), [`app/db/__init__.py`](app/db/__init__.py) (connection settings and `python -m app.db check`); credentials in `config.ini`
**Follows:** `API_REQUIREMENTS.md` section 3 (data placement and privacy) and section 7 (minimal schema)

## Design rules

- **Only what the server needs.** Name, email and password hash for the account. Questionnaire answers are linked to a pseudonymous ID (`u_…`). The postcode is cut to its first 2 digits (`postcode_region`). Home hours (`home_slots`) are stored only when the user opted in to `improve_recommendations`. No location, contacts or microphone data.
- **Delete means delete.** Every personal table references `users(id)` with `ON DELETE CASCADE`, so `DELETE FROM users WHERE id = …` (called by `DELETE /v1/me`) removes all of a person's rows in one statement.
- **R results are cached, not computed here.** Rankings, adherence scores and the CO₂ forecast come from the R service and are stored so that every API read is a simple indexed query (green-software rule).
- **Constraints in the database.** Enum values, ranges (household size 1–6, runs 0–14, hours 0–23), the invite-code format, one WG per user, one check-in per user/habit/day, and unique emails are enforced by `CHECK`, `UNIQUE` and primary keys, not only by the API. The `utf8mb4_unicode_ci` collation makes the email check ignore case.
- **Times are UTC.** Every `DATETIME(6)` column holds UTC; the API converts to and from Europe/Berlin. Lists (appliances, focus areas, home slots, habit pairs) are `JSON` columns. All tables use InnoDB, so foreign keys and transactions work.
- **Secrets are never stored in clear text.** Passwords are Argon2id hashes; refresh tokens are stored as SHA-256 hashes.

## Tables

```
users ─┬─ refresh_tokens          habits (catalogue, seeded from app/data/habits.json)
       ├─ settings                  ▲
       ├─ consent_log               │ code
       ├─ profiles                  │
       ├─ recommendations ── recommendation_items
       ├─ user_habits ──────────────┤
       ├─ check_ins ────────────────┤
       ├─ quick_wins ───────────────┤
       ├─ adherence ────────────────┘
       ├─ wg_members ──── wgs ─┬─ wg_agreement_rules
       └─ wg_agreement_signatures ┤
                               └─ wg_challenges

grid_days ─┬─ grid_hours          app_meta          schema_migrations
           └─ green_windows
```

| Table | Key | Holds | Written by |
|---|---|---|---|
| `habits` | `code` | Habit catalogue (H01–H22) with category, effort, check-ins per week and the R habit ID (`r_habit_id`) | Seeded on startup from `app/data/habits.json` |
| `users` | `id` | Name, email (unique ignoring case), Argon2id hash, terms version and consent time | `POST /auth/register` |
| `refresh_tokens` | `token_hash` | SHA-256 of each refresh token, expiry, revoked flag | Login, refresh, logout |
| `settings` | `user_id` | `share_progress_with_wg`, `improve_recommendations`, `reminders` | `PUT /me/settings`, `PUT /me/profile` |
| `consent_log` | `id` | Every terms acceptance and every change of `improve_recommendations` | Register, settings |
| `profiles` | `user_id` | Questionnaire answers O1–O6, `postcode_region`, plan start (`created_on`) | `PUT /me/profile` |
| `recommendations` | `user_id` | Latest R ranking: model source, fallback flag, time | Profile save, nightly job |
| `recommendation_items` | `user_id, position` | Ranked habits with R's relevance, CO₂ estimate (kg/year) and explanation | Same |
| `user_habits` | `user_id, code` | Plan status (`active` / `dismissed`), start date, dismissed-until date, R's CO₂ estimate at start | Start / dismiss |
| `check_ins` | `user_id, code, date` | Check-ins with time, state (`done` / `partial`) and CO₂ saved | `PUT /me/habits/{code}/check-ins/{date}` |
| `quick_wins` | `user_id, code` | Done date of one-time actions | `PUT /me/quick-wins/{code}` |
| `adherence` | `user_id, code` | R's adherence result: status, prompt action, rolling 2-week rate | Nightly job |
| `wgs` | `id` | WG name, unique invite code (`WORD-NN`), join counter for avatar colours | `/wgs` endpoints |
| `wg_members` | `user_id` | Membership (one WG per user), join time, avatar colour | Join, leave |
| `wg_agreement_rules` | `wg_id, position` | Agreement rules, optionally linked to a habit | `PUT /wgs/current/agreement` |
| `wg_agreement_signatures` | `wg_id, user_id` | Who signed, in order | `POST /wgs/current/agreement/sign` |
| `wg_challenges` | `wg_id, month` | The month's challenge habit and goal (fixed once created) | First WG view in a month |
| `grid_days` | `date` | Forecast metadata per Berlin date (kind, source, generated time, stale flag) | Grid job (from R) |
| `grid_hours` | `date, hour` | CO₂ intensity per hour (g/kWh) | Grid job |
| `green_windows` | `date, window_id` | R's 3-hour green windows with mean intensity | Grid job |
| `app_meta` | `key` | Small JSON state: `grid_updated_at`, last nightly job report | Jobs |
| `schema_migrations` | `name` | Left over from the first version, which created the schema itself; the API no longer uses it | — |

Indexes besides the primary keys: `users.email` (unique), `check_ins (code, date)` for WG challenge counts,
`check_ins (user_id, date)` for the dashboard, `wg_members (wg_id, joined_at, seq)`, `refresh_tokens (user_id)`,
`consent_log (user_id, id)`.

## Connection

The API reads the credentials from the `[database]` section of `config.ini` (copy `config.example.ini`; the real file
is not committed): `host`, `port`, `user`, `password`, `name`, and optionally `unix_socket`
(XAMPP: `/Applications/XAMPP/xamppfiles/var/mysql/mysql.sock`). It opens connections only when a request needs one.
Test them with `python -m app.db check`, which lists any missing table.

## Creating and changing the schema

- The API **does not create or change tables.** Create the database by importing `database_backup/hec_backup.sql`
  (XAMPP `mysql` client or phpMyAdmin **Import**). The file creates the `hec` database itself.
- The habit catalogue rows in `habits` come from the backup; the API serves the catalogue from
  `app/data/habits.json`, so keep the two in step when habits change.
- To change the schema, change the database (e.g. in phpMyAdmin), update `app/db/mysql.py` and
  `EXPECTED_TABLES` in `app/db/__init__.py`, then export a new backup (`database_backup/README.md`).

## Useful queries

```sql
-- Check-ins in green hours vs outside, per habit
SELECT code, state, count(*) FROM check_ins GROUP BY code, state ORDER BY code;

-- Users who allow their data to be used for model training (section 3)
SELECT u.id FROM users u JOIN settings s ON s.user_id = u.id WHERE s.improve_recommendations;

-- Today's green windows
SELECT * FROM green_windows WHERE date = CURDATE() ORDER BY mean_grams_per_kwh;
```

## For the R service

R can read the same database later (`DBI` + `RMariaDB`). Training queries must exclude users whose
`settings.improve_recommendations` is `false` (`API_REQUIREMENTS.md` section 3). Today the backend still talks to R
only over HTTP, and R does not read the database.
