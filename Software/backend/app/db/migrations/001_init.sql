-- Home Energy Coach: initial MySQL / MariaDB schema
-- Tested with MariaDB 10.4 (XAMPP); also valid for MySQL 8.0.16+ (CHECK constraints enforced).
-- Follows API_REQUIREMENTS.md section 7 (accounts, WGs, pseudonymous check-ins,
-- cached R results). Personal rows reference users(id) with ON DELETE CASCADE,
-- so DELETE FROM users removes everything stored about a person (GDPR Art. 17).
-- All DATETIME columns hold UTC. Statements are separated by a semicolon at line end.

-- ---------------------------------------------------------------------------
-- Habit catalogue (seeded from app/data/habits.json on startup)
-- ---------------------------------------------------------------------------
CREATE TABLE habits (
    code               VARCHAR(3)   NOT NULL PRIMARY KEY,
    title              VARCHAR(120) NOT NULL,
    short_name         VARCHAR(40)  NOT NULL,
    category           VARCHAR(10)  NOT NULL,
    topic              VARCHAR(40)  NULL,
    effort             TINYINT      NULL,
    impact             TINYINT      NULL,
    metric             VARCHAR(80)  NULL,
    pairs_with         JSON         NOT NULL,
    requires_appliance VARCHAR(20)  NULL,
    checkins_per_week  TINYINT      NOT NULL DEFAULT 0,
    r_habit_id         VARCHAR(3)   NULL UNIQUE,   -- id in the R catalogue (r_service/data/habits_catalogue.csv)
    catalogue_version  VARCHAR(20)  NOT NULL,
    CONSTRAINT habits_code_chk     CHECK (code REGEXP '^H[0-9]{2}$'),
    CONSTRAINT habits_category_chk CHECK (category IN ('timing', 'reduction', 'one_time')),
    CONSTRAINT habits_effort_chk   CHECK (effort BETWEEN 1 AND 3),
    CONSTRAINT habits_impact_chk   CHECK (impact BETWEEN 1 AND 3)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- Accounts
-- ---------------------------------------------------------------------------
CREATE TABLE users (
    id            VARCHAR(32)  NOT NULL PRIMARY KEY,
    name          VARCHAR(50)  NOT NULL,
    email         VARCHAR(254) NOT NULL,       -- utf8mb4_unicode_ci: UNIQUE ignores case
    password_hash VARCHAR(255) NOT NULL,       -- Argon2id
    created_at    DATETIME(6)  NOT NULL,
    terms_version VARCHAR(20)  NOT NULL,
    consent_at    DATETIME(6)  NOT NULL,
    CONSTRAINT users_email_key UNIQUE (email),
    CONSTRAINT users_name_chk  CHECK (CHAR_LENGTH(name) BETWEEN 1 AND 50)
) ENGINE = InnoDB;

CREATE TABLE refresh_tokens (
    token_hash CHAR(64)    NOT NULL PRIMARY KEY,  -- SHA-256 of the token; the token itself is never stored
    user_id    VARCHAR(32) NOT NULL,
    expires_at DATETIME(6) NOT NULL,
    revoked    BOOLEAN     NOT NULL DEFAULT FALSE,
    INDEX refresh_tokens_user_idx (user_id),
    CONSTRAINT refresh_tokens_user_fk FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE = InnoDB;

CREATE TABLE settings (
    user_id                 VARCHAR(32) NOT NULL PRIMARY KEY,
    share_progress_with_wg  BOOLEAN     NOT NULL DEFAULT TRUE,
    improve_recommendations BOOLEAN     NOT NULL DEFAULT FALSE,  -- GDPR opt-in, excluded from training when false
    reminders               BOOLEAN     NOT NULL DEFAULT TRUE,
    CONSTRAINT settings_user_fk FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE = InnoDB;

CREATE TABLE consent_log (
    id      BIGINT      NOT NULL AUTO_INCREMENT PRIMARY KEY,
    user_id VARCHAR(32) NOT NULL,
    kind    VARCHAR(40) NOT NULL,             -- 'terms' or 'improve_recommendations'
    value   JSON        NOT NULL,
    at      DATETIME(6) NOT NULL,
    INDEX consent_log_user_idx (user_id, id),
    CONSTRAINT consent_log_user_fk FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- Questionnaire (O1-O6). Postcode is reduced to its first 2 digits.
-- ---------------------------------------------------------------------------
CREATE TABLE profiles (
    user_id                  VARCHAR(32) NOT NULL PRIMARY KEY,
    household_size           TINYINT     NOT NULL,
    flat_size                VARCHAR(10) NOT NULL,
    postcode_region          CHAR(2)     NULL,
    yearly_kwh               DOUBLE      NULL,
    hot_water                VARCHAR(20) NOT NULL,
    shower_duration          VARCHAR(10) NOT NULL,
    heating                  VARCHAR(20) NOT NULL,
    appliances               JSON        NOT NULL,
    laundry_loads_per_week   TINYINT     NULL,
    dishwasher_runs_per_week TINYINT     NULL,
    home_slots               JSON        NULL,   -- only stored with improve_recommendations = true
    washer_has_delay_timer   BOOLEAN     NOT NULL DEFAULT FALSE,
    focus_areas              JSON        NOT NULL,
    nudge_frequency          VARCHAR(20) NOT NULL,
    created_on               DATE        NOT NULL,  -- plan start
    updated_at               DATETIME(6) NOT NULL,
    CONSTRAINT profiles_user_fk FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT profiles_household_chk CHECK (household_size BETWEEN 1 AND 6),
    CONSTRAINT profiles_flat_size_chk CHECK (flat_size IN ('under_50', '50_to_80', '80_to_110', 'over_110')),
    CONSTRAINT profiles_kwh_chk       CHECK (yearly_kwh > 0),
    CONSTRAINT profiles_hot_water_chk CHECK (hot_water IN ('central_boiler', 'electric_instant', 'electric_tank', 'not_sure')),
    CONSTRAINT profiles_shower_chk    CHECK (shower_duration IN ('under_5', '5_to_10', 'over_10')),
    CONSTRAINT profiles_heating_chk   CHECK (heating IN ('gas_central', 'district', 'electric_heaters', 'heat_pump')),
    CONSTRAINT profiles_laundry_chk   CHECK (laundry_loads_per_week BETWEEN 0 AND 14),
    CONSTRAINT profiles_dish_chk      CHECK (dishwasher_runs_per_week BETWEEN 0 AND 14),
    CONSTRAINT profiles_nudge_chk     CHECK (nudge_frequency IN ('weekly', 'few_times_a_week', 'daily'))
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- R recommendations (latest ranking per user)
-- ---------------------------------------------------------------------------
CREATE TABLE recommendations (
    user_id         VARCHAR(32) NOT NULL PRIMARY KEY,
    model_source    VARCHAR(60) NULL,
    forecast_source VARCHAR(60) NULL,
    fallback        BOOLEAN     NOT NULL,
    computed_at     DATETIME(6) NOT NULL,
    CONSTRAINT recommendations_user_fk FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE = InnoDB;

CREATE TABLE recommendation_items (
    user_id         VARCHAR(32) NOT NULL,
    position        SMALLINT    NOT NULL,      -- rank in R's ordering, 0 = best
    code            VARCHAR(3)  NOT NULL,
    relevance       DOUBLE      NULL,
    co2_kg_per_year DOUBLE      NULL,
    why_this        TEXT        NULL,
    PRIMARY KEY (user_id, position),
    CONSTRAINT rec_items_rec_fk   FOREIGN KEY (user_id) REFERENCES recommendations (user_id) ON DELETE CASCADE,
    CONSTRAINT rec_items_habit_fk FOREIGN KEY (code) REFERENCES habits (code)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- Habits in a user's plan, check-ins, quick wins, R adherence
-- ---------------------------------------------------------------------------
CREATE TABLE user_habits (
    user_id         VARCHAR(32) NOT NULL,
    code            VARCHAR(3)  NOT NULL,
    status          VARCHAR(10) NOT NULL,
    started_on      DATE        NULL,
    dismissed_until DATE        NULL,
    co2_kg_per_year DOUBLE      NULL,          -- R's estimate when the habit was started
    PRIMARY KEY (user_id, code),
    CONSTRAINT user_habits_user_fk  FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT user_habits_habit_fk FOREIGN KEY (code) REFERENCES habits (code),
    CONSTRAINT user_habits_status_chk CHECK (status IN ('active', 'automatic', 'dismissed'))
) ENGINE = InnoDB;

CREATE TABLE check_ins (
    user_id      VARCHAR(32) NOT NULL,
    code         VARCHAR(3)  NOT NULL,
    date         DATE        NOT NULL,
    occurred_at  DATETIME(6) NULL,
    state        VARCHAR(10) NOT NULL,
    co2_saved_kg DOUBLE      NULL,
    PRIMARY KEY (user_id, code, date),         -- makes PUT check-ins idempotent
    INDEX check_ins_code_date_idx (code, date),     -- WG challenge counts
    INDEX check_ins_user_date_idx (user_id, date),  -- dashboard
    CONSTRAINT check_ins_user_fk  FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT check_ins_habit_fk FOREIGN KEY (code) REFERENCES habits (code),
    CONSTRAINT check_ins_state_chk CHECK (state IN ('done', 'partial'))
) ENGINE = InnoDB;

CREATE TABLE quick_wins (
    user_id VARCHAR(32) NOT NULL,
    code    VARCHAR(3)  NOT NULL,
    done_at DATE        NOT NULL,
    PRIMARY KEY (user_id, code),
    CONSTRAINT quick_wins_user_fk  FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT quick_wins_habit_fk FOREIGN KEY (code) REFERENCES habits (code)
) ENGINE = InnoDB;

CREATE TABLE adherence (
    user_id          VARCHAR(32) NOT NULL,
    code             VARCHAR(3)  NOT NULL,
    status           VARCHAR(10) NULL,         -- R: forming / stable / at_risk
    prompt_action    VARCHAR(10) NULL,         -- R: keep / fade / resume
    rolling_2wk_rate DOUBLE      NULL,
    weeks_tracked    INT         NULL,
    computed_at      DATETIME(6) NOT NULL,
    PRIMARY KEY (user_id, code),
    CONSTRAINT adherence_user_fk  FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT adherence_habit_fk FOREIGN KEY (code) REFERENCES habits (code)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- WGs (shared flats)
-- ---------------------------------------------------------------------------
CREATE TABLE wgs (
    id           VARCHAR(32) NOT NULL PRIMARY KEY,
    name         VARCHAR(50) NOT NULL,
    invite_code  VARCHAR(20) NOT NULL,
    joined_count INT         NOT NULL DEFAULT 0,  -- drives avatar colour order
    created_at   DATETIME(6) NOT NULL,
    CONSTRAINT wgs_invite_key UNIQUE (invite_code),
    CONSTRAINT wgs_invite_chk CHECK (invite_code REGEXP '^[A-Z]+-[0-9]{2}$'),
    CONSTRAINT wgs_name_chk   CHECK (CHAR_LENGTH(name) BETWEEN 1 AND 50)
) ENGINE = InnoDB;

CREATE TABLE wg_members (
    user_id      VARCHAR(32) NOT NULL PRIMARY KEY,  -- one WG per user
    wg_id        VARCHAR(32) NOT NULL,
    joined_at    DATETIME(6) NOT NULL,
    seq          BIGINT      NOT NULL,
    avatar_color VARCHAR(12) NOT NULL,
    INDEX wg_members_wg_idx (wg_id, joined_at, seq),
    CONSTRAINT wg_members_user_fk FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CONSTRAINT wg_members_wg_fk   FOREIGN KEY (wg_id) REFERENCES wgs (id) ON DELETE CASCADE,
    CONSTRAINT wg_members_color_chk CHECK (avatar_color IN ('green_soft', 'lime', 'card'))
) ENGINE = InnoDB;

CREATE TABLE wg_agreement_rules (
    wg_id      VARCHAR(32)  NOT NULL,
    position   SMALLINT     NOT NULL,
    rule_text  VARCHAR(200) NOT NULL,
    habit_code VARCHAR(3)   NULL,
    PRIMARY KEY (wg_id, position),
    CONSTRAINT wg_rules_wg_fk    FOREIGN KEY (wg_id) REFERENCES wgs (id) ON DELETE CASCADE,
    CONSTRAINT wg_rules_habit_fk FOREIGN KEY (habit_code) REFERENCES habits (code)
) ENGINE = InnoDB;

CREATE TABLE wg_agreement_signatures (
    wg_id    VARCHAR(32) NOT NULL,
    user_id  VARCHAR(32) NOT NULL,
    position INT         NOT NULL,              -- signing order
    PRIMARY KEY (wg_id, user_id),
    CONSTRAINT wg_sign_wg_fk   FOREIGN KEY (wg_id) REFERENCES wgs (id) ON DELETE CASCADE,
    CONSTRAINT wg_sign_user_fk FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
) ENGINE = InnoDB;

CREATE TABLE wg_challenges (
    wg_id      VARCHAR(32) NOT NULL,
    month      CHAR(7)     NOT NULL,            -- YYYY-MM
    habit_code VARCHAR(3)  NOT NULL,
    goal       INT         NOT NULL,
    PRIMARY KEY (wg_id, month),
    CONSTRAINT wg_challenges_wg_fk    FOREIGN KEY (wg_id) REFERENCES wgs (id) ON DELETE CASCADE,
    CONSTRAINT wg_challenges_habit_fk FOREIGN KEY (habit_code) REFERENCES habits (code),
    CONSTRAINT wg_challenges_goal_chk CHECK (goal > 0)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- Grid intensity cache (R forecast, written by the grid job)
-- ---------------------------------------------------------------------------
CREATE TABLE grid_days (
    date         DATE        NOT NULL PRIMARY KEY,
    kind         VARCHAR(10) NOT NULL,
    source       VARCHAR(40) NOT NULL,
    generated_at DATETIME(6) NULL,
    is_stale     BOOLEAN     NOT NULL DEFAULT FALSE,
    CONSTRAINT grid_days_kind_chk CHECK (kind IN ('actual', 'forecast', 'mixed'))
) ENGINE = InnoDB;

CREATE TABLE grid_hours (
    date          DATE    NOT NULL,
    hour          TINYINT NOT NULL,
    grams_per_kwh INT     NULL,
    PRIMARY KEY (date, hour),
    CONSTRAINT grid_hours_day_fk FOREIGN KEY (date) REFERENCES grid_days (date) ON DELETE CASCADE,
    CONSTRAINT grid_hours_hour_chk CHECK (hour BETWEEN 0 AND 23)
) ENGINE = InnoDB;

CREATE TABLE green_windows (
    date               DATE        NOT NULL,
    window_id          INT         NOT NULL,
    start_hour         TINYINT     NOT NULL,
    end_hour           TINYINT     NOT NULL,
    mean_grams_per_kwh INT         NOT NULL,
    grid_status        VARCHAR(10) NULL,
    PRIMARY KEY (date, window_id),
    CONSTRAINT green_windows_day_fk FOREIGN KEY (date) REFERENCES grid_days (date) ON DELETE CASCADE,
    CONSTRAINT green_windows_start_chk CHECK (start_hour BETWEEN 0 AND 23),
    CONSTRAINT green_windows_end_chk   CHECK (end_hour BETWEEN 1 AND 24)
) ENGINE = InnoDB;

-- ---------------------------------------------------------------------------
-- Small key/value state (e.g. grid_updated_at, last nightly report)
-- ---------------------------------------------------------------------------
CREATE TABLE app_meta (
    meta_key VARCHAR(64) NOT NULL PRIMARY KEY,
    value    JSON        NULL
) ENGINE = InnoDB;
