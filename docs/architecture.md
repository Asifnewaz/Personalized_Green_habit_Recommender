# System Architecture Document — Home Energy Coach

**Course:** High Integrity Systems (WS 2026/27) — Frankfurt University of Applied Sciences  
**Supervisor:** Prof. Dr. Christina Andersson  
**Authors:** Madhusudan Ambulkar, Zafar, Newaz  
**Sprint:** Sprint 2–4 (Architecture, Modelling & R Analytics Implementation)

---

## 1. Architectural Overview & Layered Design

The **Home Energy Coach** employs a decoupled, four-tier client-server architecture designed for high integrity, strict separation of concerns, and green software efficiency:

1. **Presentation Layer (Native iOS Client — UIKit):** Handles student onboarding, weekly schedule configuration, personalized habit recommendation cards (12-habit catalogue), and daily check-in interactions. Communicates over HTTPS/JSON with the API Gateway.
2. **Application & API Gateway Layer (Python FastAPI):** Acts as the central orchestrator, authentication boundary, request validator (Pydantic schemas), and asynchronous job scheduler. Isolates the iOS client from direct database access and R microservice internals.
3. **Persistence Layer (MySQL):** Relational source of truth storing normalized user household profiles (`users`), habit catalogue (`habits`), user commitments (`commitments`), longitudinal check-ins (`checkins`), cached SMARD grid intensity series (`grid_intensity`), and forecast/recommendation outputs (`recommendations`).
4. **Analytical & ML Microservice Layer (Containerized R + `plumber`):** Executes SMARD + UBA grid ingestion, multi-seasonal time series forecasting (`reg_arima_cal` when day-ahead wind/solar/load regressors are available, with fallback across `harmonic_arima`, `stl_ets`, and `snaive_24h`, plus 24h/168h MSTL decomposition), logistic-regression habit recommendation (`stats::glm` with documented hand-set fallback weights), and opportunity-based habit adherence evaluation.

---

## 2. Core Architectural Constraints & Design Justifications

### 2.1 Strict Separation of `plumber` Transport vs. Domain R Modules
Per supervisor architectural review, **`plumber` is restricted strictly to REST endpoint routing, HTTP request parsing, and JSON serialization**. No statistical, data-wrangling, or machine learning logic is permitted inside `plumber.R` endpoint definitions. All analytical execution is encapsulated within modular, unit-tested internal R scripts (`r_service/R/`) and CRAN packages:
- **Data Ingestion & Wrangling:** `dplyr`, `tidyr`, `readr`, `purrr`, `lubridate`, `httr2` (10 Bundesnetzagentur SMARD per-source generation filters weighted by official UBA emission factors, with shared grid-status bands in `grid_status.R`).
- **Time Series Analysis & Forecasting:** `forecast` (multi-seasonal 24h/168h MSTL decomposition, rolling-origin back-testing of `reg_arima_cal`, Harmonic ARIMA, STL+ETS, and 24h seasonal naive, plus non-overlapping 3-hour green window selection).
- **Habit Recommendation & Calibration:** `stats::glm` (binomial logistic regression trained on habit-relevance survey ratings with a documented hand-set weight fallback until $\ge 30$ respondents exist; CO₂ savings normalized to $\text{kg CO}_2/\text{year}$ using carrier-specific UBA/heating emission factors, paired with `Precision@5` evaluation via `precision_at_k()` and `evaluate_precision_at_k()`).
- **Adherence Tracking:** `dplyr`, `lubridate` (opportunity-based weekly adherence rules classifying habits as `forming`, `stable`, or `at_risk` to control prompt fading and resumption).

### 2.2 Green Software Engineering: Scheduled Nightly Batch Execution
Rather than running computationally expensive SMARD downloads, rolling back-tests, and model training synchronously on every mobile API request, the system enforces an **asynchronous nightly batch execution pattern**:
- **Low-Carbon Compute Alignment:** Scheduled jobs trigger `POST /jobs/nightly` during off-peak overnight windows (e.g., `02:00 CET`), avoiding daytime peak grid load and minimizing idle container CPU wake-ups.
- **Fast Daytime Lookups:** During daytime usage, `GET /green-hours`, `GET /evaluation`, `POST /recommendations`, and `POST /habit-trends` serve cached forecast snapshots (with read-time staleness checks against `expiry`) or lightweight scoring without retraining models.
- **Fault Isolation:** If the R analytics container experiences a transient SMARD API timeout, the service degrades gracefully by serving the last cached forecast snapshot flagged with `is_stale = true` (and falling back to default grid intensities for on-demand recommendations).

---

## 3. Component Summary

| Layer | Technology | Primary Responsibilities |
| :--- | :--- | :--- |
| **Mobile Client** | UIKit (iOS) | Onboarding form, schedule picker, habit feed, daily check-in logging |
| **Backend API** | Python FastAPI | JWT auth, CRUD endpoints, Pydantic validation, nightly cron trigger |
| **Database** | MySQL | ACID persistence for user profiles, check-ins, SMARD cache, ML outputs |
| **Analytics Service** | Containerized R + `plumber` | Thin HTTP wrapper exposing `/health`, `/jobs/nightly`, `/green-hours`, `/recommendations`, `/habit-trends`, `/evaluation` (`forecast`, `stats::glm`, `dplyr`, `httr2`) |
| **External Data** | SMARD REST API | Hourly German electricity generation mix across 10 energy-source filters weighted by UBA emission factors |

---

## 4. UML Modelling Artifacts

All source diagrams are maintained as version-controlled PlantUML files under `docs/uml/`:
- `01_use_case.puml` — Student, Backend Scheduler, and External SMARD API interactions.
- `02_class_diagram.puml` — Domain entities (`User`, `Habit`, `Commitment`, `CheckIn`, `GridIntensity`, `Recommendation`) and R service boundary (`PlumberRouter` + `AnalyticsEngine`).
- `03_activity_diagram.puml` — End-to-end onboarding, nightly batch forecast/training pipeline, and daily check-in workflow.
- `04_sequence_diagram.puml` — Synchronous mobile recommendation/check-in flow vs. asynchronous nightly batch execution flow.