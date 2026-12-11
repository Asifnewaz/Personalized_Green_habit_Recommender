# Home Energy Coach — Backend API

Implements the public REST API in [`API_REQUIREMENTS.md`](API_REQUIREMENTS.md) (all `/v1` endpoints of section 5).

**API documentation:** [`API_REFERENCE.md`](API_REFERENCE.md) (every endpoint with examples) and [`openapi.json`](openapi.json). Regenerate the spec after changing endpoints with `HEC_STORE=memory python -c "import json; from app.main import app; json.dump(app.openapi(), open('openapi.json', 'w'), indent=2, ensure_ascii=False)"`.

## Stack choice

**FastAPI (Python).** `API_REQUIREMENTS.md` and the architecture document on the R branch both name FastAPI.
`TECH_STACK_AND_SUSTAINABILITY.md` prefers Go but lists FastAPI as the fallback "if nobody on the team can write
Go", and leaves the choice open (its section 6, question 1). The team already knows Python, and the R contract tests
in section 6 are planned in `pytest`. To keep the footprint low, run **one** Uvicorn worker, as that document asks.

## Storage: MySQL (XAMPP MariaDB)

The API stores everything in the MySQL database `hec`, whose schema is the backup in
[`../../database_backup/hec_backup.sql`](../../database_backup/hec_backup.sql) (21 tables plus the seeded habit
catalogue; see [`DATABASE.md`](DATABASE.md)). **The API does not create tables and does not need a database
until you give it credentials:** they go in `config.ini` (see [Run](#run)).

All storage goes through the `Repository` interface in `app/repository.py`:

| Implementation | Use |
|---|---|
| `MySQLRepository` (`app/db/mysql.py`) | The real database, using `[database]` in `config.ini` |
| `InMemoryRepository` | Tests, and demos with `HEC_STORE=memory` (data is lost on restart) |

## R stays the analysis tool

The backend does no modelling. It calls the R plumber service from branch `Feature/Sprint3-R-Analytics-Engine`
(`r_service/plumber.R`) and stores the results:

| R endpoint | Called by | Stored as |
|---|---|---|
| `POST /recommendations` | `PUT /me/profile` (the only synchronous call, 1.5 s timeout) and the nightly job | per-user ranking, `est_co2_kg_year` |
| `GET /green-hours` | grid job | hourly intensity + R's 3-hour green windows per date |
| `POST /habit-trends` | nightly job, with weekly opportunity rows built from check-ins | adherence status (`forming` / `stable` / `at_risk`) |
| `POST /jobs/nightly` | nightly job | — (R writes its own outputs) |
| `GET /health` | `GET /v1/ready` | — |

If R cannot be reached, `PUT /me/profile` returns a rule-based plan marked `"fallback": true` (section 5.3), and
`/grid/intensity` answers `503` with `Retry-After` until the grid job has run.

The scheduler triggers the jobs through `POST /internal/jobs/grid` and `POST /internal/jobs/nightly` with the header
`X-Internal-Token: $HEC_INTERNAL_TOKEN` (keep `/internal` off the public proxy), or with `python -m app.jobs grid|nightly`.

### Habit codes: API vs R

The API uses the iOS codes (H01–H22). The R catalogue has 12 habits with its own numbering, so
`app/data/habits.json` maps each API code to an R `habit_id` (`r_habit_id`). Known gaps for the team:

- R `H05` (heating setback) has no API code, so it is skipped.
- API H04, H08, H12, H19 and H21 have no R habit, so R never ranks them (they appear only as lower-ranked alternatives).
- H06, H10, H11, H13, H15 and H16 are still undefined (`Home_Energy_Coach_Habit_Catalogue.xlsx` is not in the repo), so `GET /habits` serves 16 habits, not 22.

### Fields that stay `null` until R provides them

`user_type` (no k-means endpoint yet), `footprint_kg_per_month`, habit `impact` and `savings` in `/habits`,
`effect` (before/after test) and Impact `comparisons`. `automaticity` is R's rolling 2-week adherence rate as an
interim value. CO₂ per check-in is R's per-user `est_co2_kg_year` divided by the habit's check-ins per year.

## Run

**1. Database (once).** Start **MySQL Database** in the XAMPP control panel (`/Applications/XAMPP/manager-osx.app`,
tab *Manage Servers*). If the `hec` database does not exist yet, import the backup (it creates `hec`):

```bash
cd /Applications/XAMPP/xamppfiles/htdocs/Personalized_Green_habit_Recommender
/Applications/XAMPP/xamppfiles/bin/mysql -u root < database_backup/hec_backup.sql
```

or in phpMyAdmin (<http://localhost/phpmyadmin>): **Import** → `hec_backup.sql` → **Go**.

**2. Credentials (once).** Copy the template and fill in your values:

```bash
cd Software/backend
cp config.example.ini config.ini
```

| Section | Keys |
|---|---|
| `[database]` | `host`, `port`, `user`, `password`, `name`, optional `unix_socket` (XAMPP default: `127.0.0.1`, `3306`, `root`, empty password, `hec`) |
| `[security]` | `jwt_secret` (long random string), `internal_token` (for the scheduler) |
| `[r_service]` | `url` of the R plumber service, `timeout_seconds` |
| `[app]` | `min_app_version`, `login_required` |

`config.ini` is in `.gitignore`, so the password stays on your machine. Environment variables override the file
(`HEC_DB_HOST`, `HEC_DB_PORT`, `HEC_DB_USER`, `HEC_DB_PASSWORD`, `HEC_DB_NAME`, `HEC_DB_SOCKET`, `HEC_JWT_SECRET`,
`HEC_INTERNAL_TOKEN`, `HEC_R_SERVICE_URL`, `HEC_R_TIMEOUT_S`, `HEC_MIN_APP_VERSION`, `HEC_LOGIN_REQUIRED`), and
`HEC_CONFIG=/path/file.ini` points to a different file.

**3. Start the API.**

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
python -m app.db check        # tests the credentials and lists any missing table
uvicorn app.main:app --reload
```

Open <http://localhost:8000/docs>. Without `[database]` credentials the API refuses to start and says what is missing;
`HEC_STORE=memory uvicorn app.main:app` runs it without a database.

## Test

```bash
pytest
```

The tests use the in-memory store and a fake R service that returns payloads in the same shape as `plumber.R`;
they never read `config.ini`. To run the whole suite against MySQL too, load the backup into a **separate** test
database (its rows are deleted before each test) and name it:

```bash
sed 's/`hec`/`hec_test`/g' ../../database_backup/hec_backup.sql | /Applications/XAMPP/xamppfiles/bin/mysql -u root
HEC_TEST_DB_NAME=hec_test pytest      # also HEC_TEST_DB_HOST/PORT/USER/PASSWORD/SOCKET
```

A contract test against a running R container (section 6) is still to do.

## Not done yet

- Password reset (`/auth/password-reset` returns `501`; there is no design).
- `Idempotency-Key` header on `POST` creates (all retried writes are already `PUT` or idempotent `POST`).
- German server texts (`Accept-Language`); responses carry `reason_code` and English `text`.
- Typed response models in the OpenAPI spec (request bodies are typed).
- Green-software metrics are kept in memory per process; a nightly aggregation into an `api_metrics` table is still to do.
- Scheduled purge of expired refresh tokens (section 6.1); `DELETE /me` already removes a user's rows at once.
