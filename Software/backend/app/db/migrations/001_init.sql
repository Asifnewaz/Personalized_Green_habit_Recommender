-- Home Energy Coach: initial PostgreSQL schema
-- Follows API_REQUIREMENTS.md section 7 (accounts, WGs, pseudonymous check-ins,
-- cached R results). Personal rows reference users(id) with ON DELETE CASCADE,
-- so DELETE FROM users removes everything stored about a person (GDPR Art. 17).

-- ---------------------------------------------------------------------------
-- Habit catalogue (seeded from app/data/habits.json on startup)
-- ---------------------------------------------------------------------------
CREATE TABLE habits (
    code               text PRIMARY KEY CHECK (code ~ '^H[0-9]{2}$'),
    title              text NOT NULL,
    short_name         text NOT NULL,
    category           text NOT NULL CHECK (category IN ('timing', 'reduction', 'one_time')),
    topic              text,
    effort             smallint CHECK (effort BETWEEN 1 AND 3),
    impact             smallint CHECK (impact BETWEEN 1 AND 3),
    metric             text,
    pairs_with         text[] NOT NULL DEFAULT '{}',
    requires_appliance text,
    checkins_per_week  smallint NOT NULL DEFAULT 0,
    r_habit_id         text UNIQUE,          -- id in the R catalogue (r_service/data/habits_catalogue.csv)
    catalogue_version  text NOT NULL
);

-- ---------------------------------------------------------------------------
-- Accounts
-- ---------------------------------------------------------------------------
CREATE TABLE users (
    id            text PRIMARY KEY,
    name          text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 50),
    email         text NOT NULL,
    password_hash text NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now(),
    terms_version text NOT NULL,
    consent_at    timestamptz NOT NULL
);
CREATE UNIQUE INDEX users_email_lower_key ON users (lower(email));

CREATE TABLE refresh_tokens (
    token_hash text PRIMARY KEY,               -- SHA-256 of the token; the token itself is never stored
    user_id    text NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    expires_at timestamptz NOT NULL,
    revoked    boolean NOT NULL DEFAULT false
);
CREATE INDEX refresh_tokens_user_idx ON refresh_tokens (user_id);

CREATE TABLE settings (
    user_id                 text PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    share_progress_with_wg  boolean NOT NULL DEFAULT true,
    improve_recommendations boolean NOT NULL DEFAULT false,   -- GDPR opt-in, excluded from training when false
    reminders               boolean NOT NULL DEFAULT true
);

CREATE TABLE consent_log (
    id      bigserial PRIMARY KEY,
    user_id text NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    kind    text NOT NULL,                     -- 'terms' or 'improve_recommendations'
    value   jsonb NOT NULL,
    at      timestamptz NOT NULL
);
CREATE INDEX consent_log_user_idx ON consent_log (user_id, id);

-- ---------------------------------------------------------------------------
-- Questionnaire (O1-O6). Postcode is reduced to its first 2 digits.
-- ---------------------------------------------------------------------------
CREATE TABLE profiles (
    user_id                  text PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    household_size           smallint NOT NULL CHECK (household_size BETWEEN 1 AND 6),
    flat_size                text NOT NULL CHECK (flat_size IN ('under_50', '50_to_80', '80_to_110', 'over_110')),
    postcode_region          char(2),
    yearly_kwh               double precision CHECK (yearly_kwh > 0),
    hot_water                text NOT NULL CHECK (hot_water IN ('central_boiler', 'electric_instant', 'electric_tank', 'not_sure')),
    shower_duration          text NOT NULL CHECK (shower_duration IN ('under_5', '5_to_10', 'over_10')),
    heating                  text NOT NULL CHECK (heating IN ('gas_central', 'district', 'electric_heaters', 'heat_pump')),
    appliances               text[] NOT NULL DEFAULT '{}',
    laundry_loads_per_week   smallint CHECK (laundry_loads_per_week BETWEEN 0 AND 14),
    dishwasher_runs_per_week smallint CHECK (dishwasher_runs_per_week BETWEEN 0 AND 14),
    home_slots               jsonb,            -- only stored with improve_recommendations = true
    washer_has_delay_timer   boolean NOT NULL DEFAULT false,
    focus_areas              text[] NOT NULL DEFAULT '{}',
    nudge_frequency          text NOT NULL CHECK (nudge_frequency IN ('weekly', 'few_times_a_week', 'daily')),
    created_on               date NOT NULL,    -- plan start
    updated_at               timestamptz NOT NULL
);

-- ---------------------------------------------------------------------------
-- R recommendations (latest ranking per user)
-- ---------------------------------------------------------------------------
CREATE TABLE recommendations (
    user_id         text PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    model_source    text,
    forecast_source text,
    fallback        boolean NOT NULL,
    computed_at     timestamptz NOT NULL
);

CREATE TABLE recommendation_items (
    user_id         text NOT NULL REFERENCES recommendations (user_id) ON DELETE CASCADE,
    rank            smallint NOT NULL,
    code            text NOT NULL REFERENCES habits (code),
    relevance       double precision,
    co2_kg_per_year double precision,
    why_this        text,
    PRIMARY KEY (user_id, rank)
);

-- ---------------------------------------------------------------------------
-- Habits in a user's plan, check-ins, quick wins
-- ---------------------------------------------------------------------------
CREATE TABLE user_habits (
    user_id         text NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    code            text NOT NULL REFERENCES habits (code),
    status          text NOT NULL CHECK (status IN ('active', 'automatic', 'dismissed')),
    started_on      date,
    dismissed_until date,
    co2_kg_per_year double precision,                      -- R's estimate when the habit was started
    PRIMARY KEY (user_id, code)
);

CREATE TABLE check_ins (
    user_id      text NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    code         text NOT NULL REFERENCES habits (code),
    date         date NOT NULL,
    occurred_at  timestamptz,
    state        text NOT NULL CHECK (state IN ('done', 'partial')),
    co2_saved_kg double precision,
    PRIMARY KEY (user_id, code, date)          -- makes PUT check-ins idempotent
);
CREATE INDEX check_ins_code_date_idx ON check_ins (code, date);   -- WG challenge counts
CREATE INDEX check_ins_user_date_idx ON check_ins (user_id, date); -- dashboard

CREATE TABLE quick_wins (
    user_id text NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    code    text NOT NULL REFERENCES habits (code),
    done_at date NOT NULL,
    PRIMARY KEY (user_id, code)
);

CREATE TABLE adherence (
    user_id          text NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    code             text NOT NULL REFERENCES habits (code),
    status           text,                     -- R: forming / stable / at_risk
    prompt_action    text,                     -- R: keep / fade / resume
    rolling_2wk_rate double precision,
    weeks_tracked    integer,
    computed_at      timestamptz NOT NULL,
    PRIMARY KEY (user_id, code)
);

-- ---------------------------------------------------------------------------
-- WGs (shared flats)
-- ---------------------------------------------------------------------------
CREATE TABLE wgs (
    id           text PRIMARY KEY,
    name         text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 50),
    invite_code  text NOT NULL UNIQUE CHECK (invite_code ~ '^[A-Z]+-[0-9]{2}$'),
    joined_count integer NOT NULL DEFAULT 0,   -- drives avatar colour order
    created_at   timestamptz NOT NULL
);

CREATE TABLE wg_members (
    user_id      text PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,  -- one WG per user
    wg_id        text NOT NULL REFERENCES wgs (id) ON DELETE CASCADE,
    joined_at    timestamptz NOT NULL,
    seq          bigint NOT NULL,
    avatar_color text NOT NULL CHECK (avatar_color IN ('green_soft', 'lime', 'card'))
);
CREATE INDEX wg_members_wg_idx ON wg_members (wg_id, joined_at, seq);

CREATE TABLE wg_agreement_rules (
    wg_id      text NOT NULL REFERENCES wgs (id) ON DELETE CASCADE,
    position   smallint NOT NULL,
    text       text NOT NULL,
    habit_code text REFERENCES habits (code),
    PRIMARY KEY (wg_id, position)
);

CREATE TABLE wg_agreement_signatures (
    wg_id     text NOT NULL REFERENCES wgs (id) ON DELETE CASCADE,
    user_id   text NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    position  integer NOT NULL,               -- signing order
    PRIMARY KEY (wg_id, user_id)
);

CREATE TABLE wg_challenges (
    wg_id      text NOT NULL REFERENCES wgs (id) ON DELETE CASCADE,
    month      char(7) NOT NULL,               -- YYYY-MM
    habit_code text NOT NULL REFERENCES habits (code),
    goal       integer NOT NULL CHECK (goal > 0),
    PRIMARY KEY (wg_id, month)
);

-- ---------------------------------------------------------------------------
-- Grid intensity cache (R forecast, written by the grid job)
-- ---------------------------------------------------------------------------
CREATE TABLE grid_days (
    date         date PRIMARY KEY,
    kind         text NOT NULL CHECK (kind IN ('actual', 'forecast', 'mixed')),
    source       text NOT NULL,
    generated_at timestamptz,
    is_stale     boolean NOT NULL DEFAULT false
);

CREATE TABLE grid_hours (
    date           date NOT NULL REFERENCES grid_days (date) ON DELETE CASCADE,
    hour           smallint NOT NULL CHECK (hour BETWEEN 0 AND 23),
    grams_per_kwh  integer,
    PRIMARY KEY (date, hour)
);

CREATE TABLE green_windows (
    date               date NOT NULL REFERENCES grid_days (date) ON DELETE CASCADE,
    window_id          integer NOT NULL,
    start_hour         smallint NOT NULL CHECK (start_hour BETWEEN 0 AND 23),
    end_hour           smallint NOT NULL CHECK (end_hour BETWEEN 1 AND 24),
    mean_grams_per_kwh integer NOT NULL,
    grid_status        text,
    PRIMARY KEY (date, window_id)
);

-- ---------------------------------------------------------------------------
-- Small key/value state (e.g. grid_updated_at, last nightly report)
-- ---------------------------------------------------------------------------
CREATE TABLE app_meta (
    key   text PRIMARY KEY,
    value jsonb
);
