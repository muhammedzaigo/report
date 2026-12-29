-- ============================================================================
-- Make reporting_user the owner of every report materialized view.
-- Same as step 11 of create_report_db.sql and create_report_db_prod.sql.
--
-- >>> RUN IN QUERY TOOL OF: reporting_db, as postgres
-- Run it every time after create_modules.sql: new views belong to postgres, and
-- only the owner can refresh a view, so the app's sync fails without this.
-- Safe to run more than once.
-- ============================================================================

RESET ROLE;

DO $$
DECLARE
    mv RECORD;
BEGIN
    FOR mv IN
        SELECT matviewname
        FROM pg_matviews
        WHERE schemaname = 'public'
          AND matviewowner <> 'reporting_user'
    LOOP
        EXECUTE format('ALTER MATERIALIZED VIEW public.%I OWNER TO reporting_user', mv.matviewname);
    END LOOP;
END $$;

-- Expected: one row, reporting_user | 51
SELECT matviewowner, COUNT(*) AS views
FROM pg_matviews
WHERE schemaname = 'public'
GROUP BY matviewowner;
