# Home Energy Coach — Tech Stack, Sustainability and Footprint Measurement

**Status:** Draft v0.1 · 28 Nov 2026 · for team decision before the proposal is submitted
**Related:** `Software/backend/API_REQUIREMENTS.md` (the API this stack must serve)

## At a glance

| Layer | Stack | Why we chose it | Sustainability technique | How we measure it |
|---|---|---|---|---|
| iOS app | Swift 6 + UIKit, SwiftData | Already built; native code, no rewrite needed | Native code (no JS bridge); data stored on the device; Green Hours window calculated on the phone; local notifications instead of push | MetricKit (CPU time, network bytes per day); Xcode Instruments energy tools each sprint |
| Backend API | **Go** (`net/http` + `chi`, `pgx`) · fallback FastAPI | One of the most energy-efficient mainstream languages; tiny binary; ~10–20 MB idle RAM | Reads precomputed rows only (< 5 ms CPU per request); one process; small Docker image | Middleware logs CPU time + response bytes per request; daily medians per route |
| Database | **PostgreSQL**, one small instance | Reliable, R reads it directly, also serves as the cache | No extra cache/broker services; small memory settings; only needed indexes; old data deleted | `pg_stat_statements` (top 5 expensive queries); container CPU via `docker stats` |
| Analytics | **R** batch jobs (`rocker/r-ver`, `renv`) | Required by the course; covers forecast, k-means, recommenderlab, arules | Runs once a night and exits (no always-on server); **starts in the cleanest hour of our own SMARD forecast** | `batch_runs` table (duration, CPU, memory); CO₂ saved vs a fixed 02:00 start |
| External data | SMARD (Bundesnetzagentur) | Free, official German grid data | Downloaded **once a day**, cached in PostgreSQL; raw data kept 90 days | Number of SMARD calls per day (target: 1) |
| Hosting | **One small VPS in Germany on renewable power**, Docker Compose, Caddy | Pilot-sized load; close to German users | One machine instead of many; no Kubernetes; staging only on demand; gzip/brotli + ETags | Server energy = CPU use × Cloud Carbon Footprint power model × PUE |
| CI/CD | GitHub Actions | Already in the repo | Runs only on PRs/`main`; caching; path filters; one simulator | Workflow minutes per sprint |
| Whole system | — | — | — | **SCI = ((E × I) + M) per user per day**, with I from our SMARD intensity; target ≥ 30 % less CPU and data per session than Sprint 4 |

An app that asks people to save energy must not waste energy itself. This document fixes **which technologies we use**, **why each one keeps the footprint low**, and **how we measure the app's own footprint every sprint** for the in-app "Green software" screen (10) and the final report.

---

## 1. Summary

| Layer | Choice | Fallback |
|---|---|---|
| iOS app | **Swift 6 + UIKit** (existing reference app), SwiftData for local storage | — |
| Backend API | **Go** (standard library `net/http` + `chi` router, `pgx` for PostgreSQL) | **FastAPI (Python)** if nobody on the team can write Go |
| Database | **PostgreSQL 17**, one small instance | SQLite (only if the server stays tiny) |
| Analytics | **R** (required by the course): scheduled batch jobs that read from and write to PostgreSQL | R + plumber for one synchronous endpoint, only if really needed |
| Scheduling | Container cron (`supercronic`) or a systemd timer, with batch start times chosen by our own Green Hours forecast | — |
| Hosting | **One small VPS in a German data centre powered by renewable electricity** (e.g. Hetzner, which reports 100 % hydropower for its German sites), with all services in **Docker Compose** | — |
| Notifications | **Local notifications** scheduled on the phone | Server push (APNs), not planned for v1 |
| CI/CD | GitHub Actions, run on pull requests and `main` only, with caching | — |
| Measurement | Request middleware + `docker stats` sampling + MetricKit on iOS, reported with the **SCI** method (§5) | — |

**Guiding rule:** *idle machines and unnecessary work cost more than the choice of language.* Most of the savings come from the architecture in §3. The technology choices in §2 add to them.

---

## 2. Stack per layer and why

### 2.1 iOS app: Swift 6, UIKit, SwiftData

- Native code uses less CPU and battery than cross-platform runtimes (no JavaScript bridge, no bundled engine).
- The app already exists in UIKit. Rewriting it in SwiftUI would cost team hours with no footprint benefit. **The proposal currently says SwiftUI and must be corrected to UIKit.**
- SwiftData keeps the user's own data on the device, so the app works offline and makes fewer network calls.
- Fonts and icons are bundled as assets, so nothing is downloaded at run time.

### 2.2 Backend API: Go

| Criterion | Go | FastAPI (Python) |
|---|---|---|
| Energy per unit of work | Low. Compiled, and among the most efficient mainstream languages in energy benchmarks (Pereira et al., *Energy Efficiency across Programming Languages*, SLE 2017) | Higher. Interpreted, with more CPU per request |
| Idle memory | about 10–20 MB | about 60–100 MB per worker |
| Deployment | One static binary in a `scratch`/`distroless` image (about 15 MB) | Python runtime + dependencies (about 150 MB+) |
| Concurrency | Goroutines: one process serves everything | Needs async code carefully, or several workers |
| Team fit | Needs someone who knows Go or learns it in Sprint 3 | The team already knows Python |

**Decision rule:** use Go if at least one backend owner can write it. Otherwise use FastAPI with **one** Uvicorn worker. Either way, every endpoint only reads precomputed rows (§3), so per-request work stays tiny.

Go libraries (all small and maintained): `chi` (router), `pgx` (PostgreSQL driver and pool), `golang-jwt` (tokens), `golang.org/x/crypto/argon2` (password hashing), `oapi-codegen` (code generated from the OpenAPI spec, so iOS and backend share one contract).

### 2.3 Database: PostgreSQL

- One process covers relational data, JSON (questionnaire answers), the result cache and scheduled clean-up. **No Redis, no MongoDB, no Firebase**, because every extra service is another always-on process.
- R reads and writes it directly (`DBI` + `RPostgres`), so no export files are needed.
- Configured for a small machine: `shared_buffers = 128MB`, `max_connections = 20`, `pg_stat_statements` on (to find expensive queries).
- Indexes only where queries need them (e.g. `check_ins(user_id, habit_code, date)`), and old data is cleaned up (§3.6).
- *Lighter alternative:* SQLite has no server process at all. We don't choose it because the API and the R batch write at the same time, and PostgreSQL is easier to defend in the architecture review.

### 2.4 Analytics: R as a batch job

- R does all the data analysis: SMARD forecast (regression), k-means user types, item-based collaborative filtering (`recommenderlab`), association rules (`arules`), habit automaticity and before/after tests.
- **R is not kept running all day.** It runs as a short-lived container (`docker compose run --rm r-batch …`) that starts, computes, writes its results to PostgreSQL and exits. Most of the day it uses no CPU or RAM.
- The one result needed live (the first plan after the questionnaire) is served from R-computed data. R writes the k-means **centroids** and the **habit ranking per user type** to PostgreSQL, and the API only does a nearest-centroid lookup. The analysis stays in R, and the API just looks up its results.
- Dependencies are pinned with `renv`. The image is built on `rocker/r-ver` with only the needed packages.

### 2.5 Hosting

- **One VPS** (e.g. 2 vCPU / 4 GB RAM) runs everything: API, PostgreSQL, scheduled R jobs and a reverse proxy (Caddy, which handles automatic TLS and compression).
- **Location: Germany, renewable power.** Hetzner, for example, states that its German data centres use 100 % hydropower and are cooled mainly with outside air. Short distances to our German users also mean less network transfer energy.
- **No Kubernetes, no microservices, no separate managed cloud services.** For a pilot with a few dozen users, each would add idle infrastructure for no benefit.
- Staging is started only when needed (`docker compose up` on demand), not left running.

### 2.6 CI/CD

- Workflows run on pull requests and pushes to `main`, never on a timer.
- Dependency caches for Go modules, R packages (`renv`) and SwiftPM.
- `paths:` filters, so iOS changes don't rebuild the backend and the other way round.
- iOS UI tests run on one simulator, not a full device matrix.

---

## 3. Architecture choices that reduce the footprint

```
                ┌─────────────────────────── one VPS (Germany, renewable power) ───────────────────────────┐
iOS app ──TLS──▶│ Caddy (gzip/brotli) ─▶ API (Go) ─▶ PostgreSQL ◀─ R batch (runs only on schedule, then exits) │
  │             └──────────────────────────────────────────────────────────────────────────────────────────┘
  └─ local data, local notifications, Green Hours window calculated on the phone
```

### 3.1 Precompute, don't compute per request
All model results (rankings, user types, automaticity, impact, forecast) are produced **once per night** and stored in PostgreSQL. Every screen is served by one indexed read. Target: median server CPU time under 5 ms per request.

### 3.2 Carbon-aware scheduling: run R in our own Green Hours
The nightly batch does not start at a fixed time. Once tomorrow's SMARD forecast has been computed (about 18:00), the scheduler picks the **cleanest hour between 00:00 and 06:00** and starts the batch then. The app follows the same advice it gives its users, and we report the saving (§5.5).

### 3.3 Fetch external data once
SMARD is downloaded **once a day**, stored, and served from our database. No user request ever triggers a SMARD call.

### 3.4 Send less data
- gzip/brotli compression on all responses (Caddy).
- `ETag` / `If-None-Match` → `304 Not Modified` for unchanged data. The habit catalogue and green software report are cached for a day.
- Small JSON: only the fields the screen shows, no images, budget under **5 KB** per response.
- No polling. The app refreshes when a screen opens or the app comes to the foreground.

### 3.5 Push work to the device where it is cheaper and more private
- The Green Hours window is calculated on the phone from the public intensity curve plus the user's home hours.
- Green-window reminders are **local notifications**, so no push server is needed.
- Check-ins are queued offline and sent in one batch when the phone is online again.

### 3.6 Keep only the data we need
- Raw SMARD data: keep 90 days (enough for the forecast and back-test), then delete it.
- Request metrics: aggregate daily, keep raw rows for 30 days.
- Deleted accounts: purged within 30 days.
Smaller tables mean smaller indexes, backups and queries.

### 3.7 Right-size and switch off
- Start on the smallest VPS that passes the load test, and grow only on measured need.
- Old Docker images are pruned and backups compressed. Logs rotate and stay at `info` level in production.

---

## 4. What we will NOT use, and why

| Avoided | Reason |
|---|---|
| Kubernetes, microservices | Control-plane overhead and idle replicas for a pilot-sized load |
| Separate cache (Redis) or message broker (Kafka, RabbitMQ) | Another always-on process; PostgreSQL + HTTP caching are enough |
| R plumber server running 24/7 | R would sit idle most of the day; batch jobs do the same work |
| Firebase or other BaaS for data | Data is stored outside the EU/our control, and we can't measure its footprint |
| Server push (APNs) for reminders | Local notifications do the job without a server |
| Analytics/ad SDKs on iOS | Extra network traffic and privacy risk; our own metrics are enough |

---

## 5. How we measure the software footprint

### 5.1 Method: Software Carbon Intensity (SCI)

We report with the Green Software Foundation's **SCI** specification (ISO/IEC 21031:2024):

```
SCI = ((E × I) + M) per R
```

| Term | Meaning | How we get it |
|---|---|---|
| **E** | Energy used by the software (kWh) | Server: CPU time × power model (§5.2). Network: bytes × energy per GB. Device: MetricKit CPU time × device power model |
| **I** | Carbon intensity of the electricity (g CO₂e/kWh) | **Our own SMARD-derived hourly intensity for Germany** (location-based). The provider's renewable contract is reported separately (market-based) |
| **M** | Embodied emissions of the hardware, share used by us | Server embodied value from the Boavizta API (or the provider's data) × our share (vCPUs used / total, time used / lifetime) |
| **R** | Functional unit | **per active user per day** (main) and **per API request** |

We report **location-based** SCI as the main figure (it shows our real effect on the grid) and **market-based** next to it. We never claim "zero" just because the electricity contract is renewable.

### 5.2 Server energy (E_server)

A VPS has no access to hardware power sensors (RAPL), so we use the power model from the **Cloud Carbon Footprint** methodology:

```
avg_watts_per_vCPU = min_watts + cpu_utilisation × (max_watts − min_watts)
E_server (kWh)     = avg_watts_per_vCPU × vCPUs × hours × PUE / 1000
```

- `cpu_utilisation`: sampled every 60 s per container with `docker stats` (API, PostgreSQL, R batch), stored in the `api_metrics` table.
- `min_watts` / `max_watts`: the CCF coefficients for the VPS's processor family (written down in `metrics/assumptions.md`).
- `PUE`: the provider's published value.
- **Cross-check (once per sprint):** run the same load test on a laptop with RAPL (`powerstat`, or Scaphandre on Linux) to check that the model is in the right range.

### 5.3 Per-request metrics (cheap, always on)

A small API middleware records, for each request: route, status, **CPU time** (process CPU before/after), **wall time**, **response bytes** (after compression) and an anonymous user/session ID. It writes them in batches every minute, not one insert per request. A daily job aggregates the data into medians and p95s per route and per user-day.

PostgreSQL: `pg_stat_statements` gives the total time per query. The 5 most expensive queries are reviewed every sprint.

R batch: the start/end time, CPU time and peak memory of each job are logged to `batch_runs`.

### 5.4 Network and device energy

- **Network:** total response bytes per user-day × an energy-per-GB factor. Published factors differ a lot, so we write the chosen value and its source in `metrics/assumptions.md` and use the same value every sprint. Trends then stay comparable even if the absolute number is uncertain.
- **iOS device:** **MetricKit** (`MXMetricPayload`) reports daily cumulative CPU time, GPU time, network bytes and launch times from pilot devices. We collect these and the payloads from the team's TestFlight builds.
- **iOS development checks:** each sprint, run Xcode Instruments' energy tools on the main flows (open Home, check in, open Green Hours) and check the Xcode Organizer energy reports. Any screen that keeps the CPU busy after it has loaded is a bug.

### 5.5 Carbon-aware scheduling saving

For every nightly batch we log `I_actual` (the intensity of the hour it ran in) and `I_fixed` (the intensity at the old fixed time, 02:00):

```
saving (g CO₂e) = E_batch × (I_fixed − I_actual)
```

This goes into the sprint report and onto the Green software screen.

### 5.6 What we report each sprint

| Metric | Unit | Target (from the proposal) |
|---|---|---|
| Median server CPU time per user session | ms | **≥ 30 % below the Sprint 4 baseline** |
| Median data transferred per user session | KB | **≥ 30 % below the Sprint 4 baseline** |
| SCI per active user per day (location-based) | g CO₂e | Falling every sprint |
| Server energy per day | Wh | — |
| R batch duration and CPU time | s | — |
| Carbon-aware scheduling saving | g CO₂e / week | — |
| iOS CPU time per session (MetricKit) | s | — |

**Sprint routine:**
1. Run the fixed load test (k6 script: 50 simulated users, 1 day of typical use) against the staging stack.
2. Export the metrics and calculate SCI with `metrics/sci.R` (written in R, so it also counts toward the R analysis).
3. Compare with the previous sprint and add **at least one optimisation** to the next sprint backlog (label `green` in Jira).
4. Update the data behind `GET /meta/green-software`, which feeds screen 10.

### 5.7 Measurement overhead

The measurement itself must stay cheap. That means no Prometheus/Grafana stack running all day, only middleware that writes in batches, `docker stats` sampled once a minute, and analysis done offline in R. If measuring costs more than 2 % of server CPU, we sample less often.

---

## 6. Decisions still open

1. **Go or FastAPI.** This depends on the backend owners' skills. Decide in Sprint 3 planning.
2. **Hosting provider and VPS size.** Confirm the provider's renewable-energy statement and PUE, and pick the size after the first load test.
3. **Energy-per-GB factor and CCF coefficients.** Choose them and write them down once, in `metrics/assumptions.md`.
4. **Proposal text.** Replace "FastAPI + plumber service" with the chosen stack, "SwiftUI" with "UIKit", and add carbon-aware batch scheduling and the SCI method.
