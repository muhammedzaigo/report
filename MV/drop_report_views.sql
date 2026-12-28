-- ============================================================================
-- Drops every report materialized view (public.mv_*), so that create_modules.sql
-- can create them again with new definitions. Source data is not touched.
--
-- REPORTS DO NOT WORK until the views are created again: run at a quiet time.
-- Run in reporting_db as postgres, in this order:
--   1. analyze_foreign_tables.sql
--   2. drop_report_views.sql  (this file)
--   3. create_modules.sql
--   4. step 11 of create_report_db*.sql (ownership; without it the app sync fails)
-- ============================================================================

RESET ROLE;

DO $$
DECLARE v text;
BEGIN
    FOR v IN SELECT matviewname FROM pg_matviews
             WHERE schemaname = 'public' AND matviewname LIKE 'mv\_%'
    LOOP
        EXECUTE format('DROP MATERIALIZED VIEW IF EXISTS public.%I CASCADE', v);
    END LOOP;
END $$;

-- Should return 0
SELECT COUNT(*) AS remaining_views
FROM pg_matviews
WHERE schemaname = 'public' AND matviewname LIKE 'mv\_%';
