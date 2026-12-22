-- Drops and re-imports the foreign tables of all four schemas.
-- Used by run_all_mvs_parallel.sh (same as steps 1-2 of refresh_schemas.sql, plus the reporting_user grants).

-- 1. Drop all foreign tables in all four schemas (CASCADE removes every MV built on them)
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT foreign_table_schema AS s, foreign_table_name AS t
             FROM information_schema.foreign_tables
             WHERE foreign_table_schema IN ('job_schema', 'user_schema', 'tracking_schema', 'accounting_schema')
    LOOP
        EXECUTE format('DROP FOREIGN TABLE IF EXISTS %I.%I CASCADE', r.s, r.t);
    END LOOP;
END $$;

-- 2. Import the complete schemas (all tables, new columns included)
IMPORT FOREIGN SCHEMA public FROM SERVER job_server        INTO job_schema;
IMPORT FOREIGN SCHEMA public FROM SERVER user_server       INTO user_schema;
IMPORT FOREIGN SCHEMA public FROM SERVER tracking_server   INTO tracking_schema;
IMPORT FOREIGN SCHEMA public FROM SERVER accounting_server INTO accounting_schema;

SELECT foreign_table_schema, count(*) AS tables
FROM information_schema.foreign_tables
WHERE foreign_table_schema IN ('job_schema', 'user_schema', 'tracking_schema', 'accounting_schema')
GROUP BY 1;

-- 3. Let reporting_user read the freshly imported foreign tables
--    (some MV files run `SET ROLE reporting_user`; tables imported as postgres are not readable by it)
DO $$
DECLARE s text;
BEGIN
    FOREACH s IN ARRAY ARRAY['job_schema', 'user_schema', 'tracking_schema', 'accounting_schema']
    LOOP
        EXECUTE format('GRANT USAGE ON SCHEMA %I TO reporting_user', s);
        EXECUTE format('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO reporting_user', s);
    END LOOP;
END $$;
