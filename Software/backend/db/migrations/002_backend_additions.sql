-- =====================================================================
-- 002_backend_additions.sql — what the API needs on top of 001_init.sql
-- Run once as the owner role (neondb_owner), after 001_init.sql.
-- 001_init.sql is left unchanged; everything here only adds to it.
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 1. Habit catalogue: effort and impact are still unknown for some
--    habits (app/data/habits.json has null), so they must be nullable.
-- ---------------------------------------------------------------------
ALTER TABLE habits
    ALTER COLUMN effort DROP NOT NULL,
    ALTER COLUMN impact DROP NOT NULL;

-- ---------------------------------------------------------------------
-- 2. Consent history for the GDPR export (§5.2): every change of
--    "accepted terms" and "improve recommendations anonymously".
-- ---------------------------------------------------------------------
CREATE TABLE consent_log (
    id       bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    user_id  uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind     text        NOT NULL CHECK (kind IN ('terms', 'improve_recommendations')),
    value    jsonb       NOT NULL,
    at       timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX consent_log_user_idx ON consent_log (user_id);

-- ---------------------------------------------------------------------
-- 3. R's per-user CO2 estimate (kg/year). The API divides it per
--    check-in, so it is kept on the ranking, on the started habit and on
--    each check-in. A rule-based plan (R unreachable) is marked.
-- ---------------------------------------------------------------------
ALTER TABLE habit_rankings
    ALTER COLUMN utility_score DROP NOT NULL,          -- the rule-based fallback has no score
    ADD COLUMN co2_kg_per_year numeric(8,2),
    ADD COLUMN forecast_source text,
    ADD COLUMN is_fallback     boolean NOT NULL DEFAULT false;

ALTER TABLE user_habits ADD COLUMN co2_kg_per_year numeric(8,2);
ALTER TABLE check_ins   ADD COLUMN co2_saved_kg    numeric(8,3);

-- ---------------------------------------------------------------------
-- 4. Grid: R marks a snapshot as stale when SMARD has no fresh data, and
--    it returns its own 3-hour green windows per date (§5.6).
-- ---------------------------------------------------------------------
ALTER TABLE grid_intensity ADD COLUMN is_stale boolean NOT NULL DEFAULT false;

CREATE TABLE green_windows (
    date               date        NOT NULL,          -- local date, Europe/Berlin
    window_id          smallint    NOT NULL,
    start_hour         smallint    NOT NULL CHECK (start_hour BETWEEN 0 AND 23),
    end_hour           smallint    NOT NULL CHECK (end_hour BETWEEN 1 AND 24),
    mean_grams_per_kwh numeric(6,1) NOT NULL CHECK (mean_grams_per_kwh >= 0),
    grid_status        text,
    generated_at       timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (date, window_id),
    CHECK (end_hour > start_hour)
);

-- ---------------------------------------------------------------------
-- 5. Per-habit adherence from R's nightly batch (user_impact in 001 is
--    per user and period, not per habit).
-- ---------------------------------------------------------------------
CREATE TABLE habit_adherence (
    user_id           uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code              text        NOT NULL REFERENCES habits(code),
    status            text,                           -- e.g. forming / stable / at_risk
    prompt_action     text,                           -- e.g. keep / fade
    rolling_2wk_rate  numeric(4,3) CHECK (rolling_2wk_rate BETWEEN 0 AND 1),
    weeks_tracked     smallint    CHECK (weeks_tracked >= 0),
    computed_at       timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, code)
);

-- ---------------------------------------------------------------------
-- 6. Job bookkeeping (last grid refresh, last nightly run).
-- ---------------------------------------------------------------------
CREATE TABLE app_meta (
    key         text        PRIMARY KEY,
    value       jsonb       NOT NULL,
    updated_at  timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 7. WG: avatar colours are handed out in join order, including members
--    who have left, so the WG keeps a counter; members keep their order.
-- ---------------------------------------------------------------------
ALTER TABLE wgs        ADD COLUMN joined_count integer NOT NULL DEFAULT 0 CHECK (joined_count >= 0);
ALTER TABLE wg_members ADD COLUMN seq          bigint  NOT NULL DEFAULT 0;

COMMIT;
