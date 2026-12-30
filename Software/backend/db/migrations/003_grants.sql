-- =====================================================================
-- 003_grants.sql — what the two login roles may do
-- Run as the owner role (neondb_owner), after 001 and 002.
-- Safe to run again: GRANT and REVOKE are idempotent.
--
--   app_api  - the FastAPI backend: reads and writes the app's data,
--              but cannot create, change or drop tables.
--   r_batch  - the R nightly batch: reads only what the models need
--              (no names, emails or passwords) and writes its outputs.
-- =====================================================================

BEGIN;

GRANT USAGE ON SCHEMA public TO app_api, r_batch;

-- ---- app_api: data access only -------------------------------------
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_api;
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_api;

-- ---- r_batch: model inputs (read) -----------------------------------
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM r_batch;
GRANT SELECT ON habits, profiles, settings, user_habits, check_ins, quick_wins
    TO r_batch;

-- ---- r_batch: model outputs (read and write) ------------------------
GRANT SELECT, INSERT, UPDATE, DELETE
    ON grid_intensity, green_windows, habit_rankings, user_impact, habit_adherence
    TO r_batch;

COMMIT;
