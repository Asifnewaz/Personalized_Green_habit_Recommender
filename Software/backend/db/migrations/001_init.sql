-- =====================================================================
-- 001_init.sql — Home Energy Coach, first database migration
-- Based on Software/backend/API_REQUIREMENTS.md §3, §4, §5 and §7.
-- Run once as the owner role (neondb_owner). PostgreSQL 17.
-- Privacy rule (§3): personal data stays on the phone; the server keeps
-- only account data plus shared and pseudonymous data.
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 1. Enums (must match the Swift enums, §4)
-- ---------------------------------------------------------------------
CREATE TYPE habit_category AS ENUM ('timing', 'reduction', 'one_time');
CREATE TYPE habit_status   AS ENUM ('next', 'active', 'automatic', 'dismissed');
CREATE TYPE check_in_state AS ENUM ('none', 'done', 'partial');
CREATE TYPE intensity_kind AS ENUM ('actual', 'forecast');

-- ---------------------------------------------------------------------
-- 2. Accounts and login (§5.1)
-- ---------------------------------------------------------------------
CREATE TABLE users (
    id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    name           text        NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 50),
    email          text        NOT NULL,
    password_hash  text        NOT NULL,              -- Argon2id, never the password
    terms_version  text        NOT NULL,
    consent_at     timestamptz NOT NULL,
    created_at     timestamptz NOT NULL DEFAULT now(),
    deleted_at     timestamptz                         -- soft delete, purged by the 03:00 job
);
-- Emails are unique case-insensitively, among accounts that are not deleted
CREATE UNIQUE INDEX users_email_unique ON users (lower(email)) WHERE deleted_at IS NULL;

CREATE TABLE refresh_tokens (
    id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash  text        NOT NULL UNIQUE,           -- store a hash, never the raw token
    expires_at  timestamptz NOT NULL,
    revoked_at  timestamptz,
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX refresh_tokens_user_idx ON refresh_tokens (user_id);

-- Failed logins, for the 5-per-15-min rate limit (§5.1)
CREATE TABLE login_attempts (
    id            bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email_lower   text        NOT NULL,
    attempted_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX login_attempts_email_time_idx ON login_attempts (email_lower, attempted_at);

-- ---------------------------------------------------------------------
-- 3. Privacy settings and questionnaire profile (§3, §5.2, §5.3)
-- ---------------------------------------------------------------------
CREATE TABLE settings (
    user_id                  uuid    PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    share_progress_with_wg   boolean NOT NULL DEFAULT true,
    improve_recommendations  boolean NOT NULL DEFAULT false,  -- GDPR opt-in, off by default
    reminders                boolean NOT NULL DEFAULT true,
    updated_at               timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE profiles (
    user_id          uuid        PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    answers          jsonb       NOT NULL,             -- O1–O6 answers (enum values from §4)
    postcode_region  char(2)     CHECK (postcode_region ~ '^[0-9]{2}$'),  -- first 2 digits only
    updated_at       timestamptz NOT NULL DEFAULT now()
);

-- ---------------------------------------------------------------------
-- 4. Habit catalogue and the user's plan (§5.4, §5.5, §5.8)
-- ---------------------------------------------------------------------
CREATE TABLE habits (
    code                 text           PRIMARY KEY CHECK (code ~ '^H[0-9]{2}$'),  -- H01–H22
    title                text           NOT NULL,
    category             habit_category NOT NULL,
    topic                text,
    effort               smallint       NOT NULL CHECK (effort BETWEEN 1 AND 3),
    impact               smallint       NOT NULL CHECK (impact BETWEEN 1 AND 3),
    co2_saving_kg_year   numeric(7,2),
    money_saving_eur_year numeric(7,2),
    is_quick_win         boolean        NOT NULL DEFAULT false,
    active               boolean        NOT NULL DEFAULT true,   -- 12 committed habits are active
    version              integer        NOT NULL DEFAULT 1
);

CREATE TABLE user_habits (
    user_id          uuid         NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code             text         NOT NULL REFERENCES habits(code),
    status           habit_status NOT NULL DEFAULT 'next',
    started_on       date,
    dismissed_until  date,
    automaticity     numeric(4,3) CHECK (automaticity BETWEEN 0 AND 1),
    updated_at       timestamptz  NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, code)
);

CREATE TABLE check_ins (
    user_id      uuid           NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code         text           NOT NULL REFERENCES habits(code),
    date         date           NOT NULL,
    occurred_at  timestamptz    NOT NULL DEFAULT now(),
    state        check_in_state NOT NULL,
    PRIMARY KEY (user_id, code, date)                  -- one check-in per habit per day
);
CREATE INDEX check_ins_code_date_idx ON check_ins (code, date);

CREATE TABLE quick_wins (
    user_id  uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code     text        NOT NULL REFERENCES habits(code),
    done_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, code)
);

-- ---------------------------------------------------------------------
-- 5. WG: group, members, agreement, challenge (§5.9)
-- ---------------------------------------------------------------------
CREATE TABLE wgs (
    id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    name         text        NOT NULL CHECK (char_length(btrim(name)) BETWEEN 1 AND 50),
    invite_code  text        NOT NULL CHECK (invite_code ~ '^[A-Z]+-[0-9]{2}$'),  -- WORD-NN
    created_at   timestamptz NOT NULL DEFAULT now(),
    closed_at    timestamptz
);
CREATE UNIQUE INDEX wgs_invite_code_active ON wgs (invite_code) WHERE closed_at IS NULL;

CREATE TABLE wg_members (
    wg_id         uuid        NOT NULL REFERENCES wgs(id) ON DELETE CASCADE,
    user_id       uuid        NOT NULL UNIQUE REFERENCES users(id) ON DELETE CASCADE,  -- one WG per user
    joined_at     timestamptz NOT NULL DEFAULT now(),
    avatar_color  text        NOT NULL CHECK (avatar_color IN ('green_soft', 'lime', 'card')),
    PRIMARY KEY (wg_id, user_id)
);
-- The "max 10 members" rule is enforced in the API when joining.

CREATE TABLE wg_agreements (
    id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
    wg_id       uuid        NOT NULL UNIQUE REFERENCES wgs(id) ON DELETE CASCADE,  -- one current agreement
    rules       jsonb       NOT NULL,   -- [{ "text": "...", "habit_code": "H08" }, ...]
    updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE wg_agreement_signatures (
    agreement_id  uuid        NOT NULL REFERENCES wg_agreements(id) ON DELETE CASCADE,
    user_id       uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    signed_at     timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (agreement_id, user_id)
);
-- Changing the rules resets signatures: the API deletes the rows in the same transaction.

CREATE TABLE wg_challenges (
    id          uuid     PRIMARY KEY DEFAULT gen_random_uuid(),
    wg_id       uuid     NOT NULL REFERENCES wgs(id) ON DELETE CASCADE,
    month       date     NOT NULL CHECK (month = date_trunc('month', month)::date),  -- 1st of month
    habit_code  text     NOT NULL REFERENCES habits(code),
    title       text     NOT NULL,
    goal        integer  NOT NULL CHECK (goal > 0),
    ends_on     date     NOT NULL,
    UNIQUE (wg_id, month)                                -- one challenge per WG per month
);
-- Contributions are counted from check_ins (state = 'done'), so they are not stored twice.

-- ---------------------------------------------------------------------
-- 6. Grid data and R outputs (§5.6, §6.1) — written by the R batch
-- ---------------------------------------------------------------------
CREATE TABLE grid_intensity (
    date          date           NOT NULL,             -- local date, Europe/Berlin
    hour          smallint       NOT NULL CHECK (hour BETWEEN 0 AND 23),
    grams_per_kwh numeric(6,1)   NOT NULL CHECK (grams_per_kwh >= 0),
    kind          intensity_kind NOT NULL,
    source        text           NOT NULL DEFAULT 'SMARD',
    model_version text,                                -- e.g. 'reg_arima_cal' for forecasts
    generated_at  timestamptz    NOT NULL DEFAULT now(),
    PRIMARY KEY (date, hour, kind)
);

-- Utility-score ranking per user, computed in the nightly R batch
CREATE TABLE habit_rankings (
    user_id        uuid        NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code           text        NOT NULL REFERENCES habits(code),
    rank           smallint    NOT NULL CHECK (rank > 0),
    utility_score  numeric(6,4) NOT NULL,
    fit            smallint    CHECK (fit BETWEEN 1 AND 3),
    reason_codes   text[]      NOT NULL DEFAULT '{}',  -- localised on the client (§2.2)
    model_version  text        NOT NULL,
    generated_at   timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, code)
);
CREATE INDEX habit_rankings_user_rank_idx ON habit_rankings (user_id, rank);

-- Adherence / impact figures per user, computed in the nightly R batch
CREATE TABLE user_impact (
    user_id               uuid         NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    period_start          date         NOT NULL,
    adherence_rate        numeric(4,3) CHECK (adherence_rate BETWEEN 0 AND 1),
    co2_saved_kg          numeric(8,2),
    money_saved_eur       numeric(8,2),
    green_hour_share      numeric(4,3) CHECK (green_hour_share BETWEEN 0 AND 1),
    model_version         text         NOT NULL,
    generated_at          timestamptz  NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, period_start)
);

-- ---------------------------------------------------------------------
-- 7. Green-software metrics (§5.11)
-- ---------------------------------------------------------------------
CREATE TABLE api_metrics (
    id              bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    route           text        NOT NULL,
    status_code     smallint    NOT NULL,
    cpu_time_ms     numeric(8,3),
    response_bytes  integer,
    recorded_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX api_metrics_route_time_idx ON api_metrics (route, recorded_at);

COMMIT;
