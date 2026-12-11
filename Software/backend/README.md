# Home Energy Coach — Backend API

Implements the public REST API in [`API_REQUIREMENTS.md`](API_REQUIREMENTS.md) (all `/v1` endpoints of section 5).

**API documentation:** [`API_REFERENCE.md`](API_REFERENCE.md) (every endpoint with examples) and [`openapi.json`](openapi.json). Regenerate the spec after changing endpoints with `python -c "import json; from app.main import app; json.dump(app.openapi(), open('openapi.json', 'w'), indent=2, ensure_ascii=False)"`.

## Stack choice

**FastAPI (Python).** `API_REQUIREMENTS.md` and the architecture document on the R branch both name FastAPI.
`TECH_STACK_AND_SUSTAINABILITY.md` prefers Go but lists FastAPI as the fallback "if nobody on the team can write
Go", and leaves the choice open (its section 6, question 1). The team already knows Python, and the R contract tests
in section 6 are planned in `pytest`. To keep the footprint low, run **one** Uvicorn worker, as that document asks.

## Storage: MySQL (XAMPP MariaDB)

All storage goes through the `Repository` interface in `app/repository.py`. The store is chosen by
`HEC_DATABASE_URL` (or `HEC_STORE`):

| Implementation | Use | Select with |
|---|---|---|
| `MySQLRepository` | **the real database** (MySQL 8 or MariaDB 10.4+, e.g. XAMPP) | `HEC_DATABASE_URL=mysql://root@127.0.0.1:3306/hec` |
| `InMemoryRepository` | quick local runs, default for tests | nothing set (`HEC_STORE=memory`) |
| `JsonFileRepository` | demo without a database server | `HEC_STORE=/path/to/store.json` |

The schema is described in [`DATABASE.md`](DATABASE.md) and defined in `app/db/migrations/001_init.sql`.
Migrations run automatically when the API starts, or by hand with `python -m app.db migrate`.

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

MySQL from XAMPP, once per machine:

1. Open the XAMPP control panel (`/Applications/XAMPP/manager-osx.app`), tab **Manage Servers**, start **MySQL Database**.
2. Create the databases (XAMPP's `root` user has no password by default):

```bash
/Applications/XAMPP/xamppfiles/bin/mysql -u root -e "CREATE DATABASE hec CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci; CREATE DATABASE hec_test CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
```

You can also create them in phpMyAdmin (<http://localhost/phpmyadmin>) with collation `utf8mb4_unicode_ci`.
If your `root` user has a password, put it in the URL: `mysql://root:PASSWORD@127.0.0.1:3306/hec`.

The API:

```bash
cd Software/backend
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt
export HEC_DATABASE_URL=mysql://root@127.0.0.1:3306/hec
HEC_JWT_SECRET=change-me HEC_INTERNAL_TOKEN=change-me uvicorn app.main:app --reload
```

Look at the data in phpMyAdmin, or with `/Applications/XAMPP/xamppfiles/bin/mysql -u root hec` (for example `SHOW TABLES;`, `SELECT * FROM users;`).

OpenAPI: <http://localhost:8000/docs>. Environment variables: `HEC_JWT_SECRET`, `HEC_R_SERVICE_URL`
(default `http://localhost:8001`), `HEC_R_TIMEOUT_S`, `HEC_DATABASE_URL`, `HEC_STORE`, `HEC_INTERNAL_TOKEN`, `HEC_MIN_APP_VERSION`,
`HEC_LOGIN_REQUIRED`.

## Test

```bash
pytest                                                          # in-memory store
HEC_TEST_DATABASE_URL=mysql://root@127.0.0.1:3306/hec_test pytest   # whole suite against MySQL
```

With `HEC_TEST_DATABASE_URL` set, every API test runs against MySQL (tables are emptied before each test;
use a separate test database), plus the checks in `tests/test_mysql.py`. The tests use a fake R service that returns payloads in the same shape as `plumber.R`. A contract test against a
running R container (section 6) is still to do.

## Not done yet

- Password reset (`/auth/password-reset` returns `501`; there is no design).
- `Idempotency-Key` header on `POST` creates (all retried writes are already `PUT` or idempotent `POST`).
- German server texts (`Accept-Language`); responses carry `reason_code` and English `text`.
- Typed response models in the OpenAPI spec (request bodies are typed).
- Green-software metrics are kept in memory per process; a nightly aggregation into an `api_metrics` table is still to do.
- Scheduled purge of expired refresh tokens (section 6.1); `DELETE /me` already removes a user's rows at once.
