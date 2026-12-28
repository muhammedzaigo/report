-- ============================================================================
-- PRODUCTION - REPORTING DATABASE SETUP (postgres_fdw)
-- Creates reporting_db, which reads the job, user, tracking and accounting databases.
-- Dev version: create_report_db.sql
-- ============================================================================

-- ============================================================================
-- HOW TO RUN - STEP BY STEP
-- 
-- Do NOT run this whole file at once: the steps use different databases.
-- Each step has a line ">>> RUN IN QUERY TOOL OF: <database>". In pgAdmin,
-- right-click that database -> Query Tool, paste only that step, press F5.
-- To confirm where you are, run: SELECT current_database();
-- Run as postgres. Stop at the first error; do not continue to the next step.
-- 
--  Step  Connect to                    What it does
--  ----  ----------------------------  ------------------------------------------
--  0     postgres                      Pre-checks (read only)
--  1     postgres                      Create report_reader and reporting_user
--  2A    prod_getfieldy_job_db         Grant read access, list custom types
--  2B    prod_getfieldy_user_db        Same, for the user database
--  2C    prod_getfieldy_tracking_db    Same, for the tracking database
--  2D    prod_getfieldy_accounting_db  Same, for the accounting database
--  3A    postgres                      Create reporting_db (run this statement alone)
--  3B    postgres                      Grant reporting_db to reporting_user
--  4     reporting_db                  Install postgres_fdw, create foreign servers
--  5     reporting_db                  Create user mappings
--  6     reporting_db                  Create schemas and grant permissions
--  7     reporting_db                  Create enum types
--  8     reporting_db                  Import the foreign tables
--  9     reporting_db                  Verify the foreign tables return data
--  10    reporting_db                  Create the views (MV/create_modules.sql)
--  11    reporting_db                  Make reporting_user the owner of the views
--  12    reporting_db                  Create the sync log (MV/report_sync_logs.sql)
--  13    reporting_db                  Final check, then configure backend-job-app
-- 
-- Passwords, host and port are the same as in the dev script.
-- The host in step 4 is the address the PostgreSQL SERVER uses to reach itself.
-- Confirm it is right for production; if not, change it in all 4 servers.
--
-- Also check:
--   * Migrations are applied on all four source databases.
--   * There is free disk space for a second copy of the reporting data.
--   * Step 10 reads all the source data: run it at a quiet time.
-- 
-- This script contains no DROP statements. If something already exists it is
-- skipped or reported as an error; nothing existing is removed.
-- ============================================================================

-- ============================================================================
-- STEP 0: PRE-CHECKS (read only)
-- >>> RUN IN QUERY TOOL OF: postgres
-- ============================================================================

-- If is_superuser is false (RDS, Cloud SQL and similar), expect permission errors in
-- steps 2 and 5: run step 2 as each database's owner, and ask for help with step 5.
SELECT current_user, version(),
       (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) AS is_superuser;

-- Should return no rows on a first run. If a role is listed, it is already in use:
-- step 1 will keep its current password, so use that password in step 5.
SELECT rolname FROM pg_roles WHERE rolname IN ('report_reader', 'reporting_user');

-- Should return no rows on a first run
SELECT datname FROM pg_database WHERE datname = 'reporting_db';

-- Size of the source databases
SELECT datname, pg_size_pretty(pg_database_size(datname)) AS size
FROM pg_database
WHERE datname IN ('prod_getfieldy_job_db', 'prod_getfieldy_user_db',
                  'prod_getfieldy_tracking_db', 'prod_getfieldy_accounting_db');


-- ============================================================================
-- STEP 1: CREATE ROLES
-- >>> RUN IN QUERY TOOL OF: postgres
-- Roles are shared by all databases on the server, so they are created only once.
-- ============================================================================

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'report_reader') THEN
        CREATE USER report_reader WITH PASSWORD 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp';
    ELSE
        RAISE NOTICE 'report_reader already exists: password not changed';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'reporting_user') THEN
        CREATE USER reporting_user WITH PASSWORD 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp';
    ELSE
        RAISE NOTICE 'reporting_user already exists: password not changed';
    END IF;
END
$$;


-- ============================================================================
-- STEP 2: GRANT READ ACCESS ON THE SOURCE DATABASES
-- >>> RUN IN QUERY TOOL OF: a different database for each of 2A-2D (shown below)
-- FOR ROLE matters: default privileges only cover tables created by that role.
-- The script assumes migrations run as the database owner. The first query in each
-- step shows the real table owners; if another role is listed, repeat the
-- ALTER DEFAULT PRIVILEGES line for it.
-- The last query lists custom types for step 7.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- STEP 2A
-- >>> RUN IN QUERY TOOL OF: prod_getfieldy_job_db
-- ----------------------------------------------------------------------------
SELECT tableowner, COUNT(*) FROM pg_tables WHERE schemaname = 'public' GROUP BY tableowner;

GRANT CONNECT ON DATABASE prod_getfieldy_job_db TO report_reader;
GRANT USAGE ON SCHEMA public TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO report_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE prod_getfieldy_job_user IN SCHEMA public
    GRANT SELECT ON TABLES TO report_reader;

SELECT format('CREATE TYPE public.%I AS ENUM (%s);', t.typname,
              string_agg(quote_literal(e.enumlabel), ', ' ORDER BY e.enumsortorder)) AS enum_types
FROM pg_type t
JOIN pg_enum e ON e.enumtypid = t.oid
GROUP BY t.typname
ORDER BY t.typname;


-- ----------------------------------------------------------------------------
-- STEP 2B
-- >>> RUN IN QUERY TOOL OF: prod_getfieldy_user_db
-- ----------------------------------------------------------------------------
SELECT tableowner, COUNT(*) FROM pg_tables WHERE schemaname = 'public' GROUP BY tableowner;

GRANT CONNECT ON DATABASE prod_getfieldy_user_db TO report_reader;
GRANT USAGE ON SCHEMA public TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO report_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE prod_getfieldy_user_user IN SCHEMA public
    GRANT SELECT ON TABLES TO report_reader;

SELECT format('CREATE TYPE public.%I AS ENUM (%s);', t.typname,
              string_agg(quote_literal(e.enumlabel), ', ' ORDER BY e.enumsortorder)) AS enum_types
FROM pg_type t
JOIN pg_enum e ON e.enumtypid = t.oid
GROUP BY t.typname
ORDER BY t.typname;


-- ----------------------------------------------------------------------------
-- STEP 2C
-- >>> RUN IN QUERY TOOL OF: prod_getfieldy_tracking_db
-- ----------------------------------------------------------------------------
SELECT tableowner, COUNT(*) FROM pg_tables WHERE schemaname = 'public' GROUP BY tableowner;

GRANT CONNECT ON DATABASE prod_getfieldy_tracking_db TO report_reader;
GRANT USAGE ON SCHEMA public TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO report_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE prod_getfieldy_tracking_user IN SCHEMA public
    GRANT SELECT ON TABLES TO report_reader;

SELECT format('CREATE TYPE public.%I AS ENUM (%s);', t.typname,
              string_agg(quote_literal(e.enumlabel), ', ' ORDER BY e.enumsortorder)) AS enum_types
FROM pg_type t
JOIN pg_enum e ON e.enumtypid = t.oid
GROUP BY t.typname
ORDER BY t.typname;


-- ----------------------------------------------------------------------------
-- STEP 2D
-- >>> RUN IN QUERY TOOL OF: prod_getfieldy_accounting_db
-- ----------------------------------------------------------------------------
SELECT tableowner, COUNT(*) FROM pg_tables WHERE schemaname = 'public' GROUP BY tableowner;

GRANT CONNECT ON DATABASE prod_getfieldy_accounting_db TO report_reader;
GRANT USAGE ON SCHEMA public TO report_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO report_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE prod_getfieldy_accounting_user IN SCHEMA public
    GRANT SELECT ON TABLES TO report_reader;

SELECT format('CREATE TYPE public.%I AS ENUM (%s);', t.typname,
              string_agg(quote_literal(e.enumlabel), ', ' ORDER BY e.enumsortorder)) AS enum_types
FROM pg_type t
JOIN pg_enum e ON e.enumtypid = t.oid
GROUP BY t.typname
ORDER BY t.typname;


-- ============================================================================
-- STEP 3: CREATE REPORTING DATABASE
-- >>> RUN IN QUERY TOOL OF: postgres
-- ============================================================================

-- >>> RUN IN QUERY TOOL OF: postgres
-- STEP 3A: select and run ONLY this statement (it cannot run inside a transaction).
-- Skip it if reporting_db already exists.
CREATE DATABASE reporting_db
    WITH OWNER = postgres
    ENCODING = 'UTF8'
    CONNECTION LIMIT = -1;

-- >>> RUN IN QUERY TOOL OF: postgres
-- STEP 3B
GRANT ALL PRIVILEGES ON DATABASE reporting_db TO reporting_user;


-- ============================================================================
-- STEP 4: INSTALL FDW AND CREATE FOREIGN SERVERS
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- An existing server is kept as is. To change its host later, use:
--   ALTER SERVER job_server OPTIONS (SET host 'new-host');
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS postgres_fdw;

CREATE SERVER IF NOT EXISTS job_server
FOREIGN DATA WRAPPER postgres_fdw
OPTIONS (host '172.17.0.1', dbname 'prod_getfieldy_job_db', port '5432');

CREATE SERVER IF NOT EXISTS user_server
FOREIGN DATA WRAPPER postgres_fdw
OPTIONS (host '172.17.0.1', dbname 'prod_getfieldy_user_db', port '5432');

CREATE SERVER IF NOT EXISTS tracking_server
FOREIGN DATA WRAPPER postgres_fdw
OPTIONS (host '172.17.0.1', dbname 'prod_getfieldy_tracking_db', port '5432');

CREATE SERVER IF NOT EXISTS accounting_server
FOREIGN DATA WRAPPER postgres_fdw
OPTIONS (host '172.17.0.1', dbname 'prod_getfieldy_accounting_db', port '5432');

-- Verify: 4 rows, with the correct host, dbname and port
SELECT srvname, srvoptions FROM pg_foreign_server ORDER BY srvname;


-- ============================================================================
-- STEP 5: CREATE USER MAPPINGS
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- Use the report_reader password in all 8 mappings. postgres needs mappings too,
-- because it runs the import and creates the views.
-- An existing mapping is kept as is. To change its password later, use:
--   ALTER USER MAPPING FOR postgres SERVER job_server OPTIONS (SET password '...');
-- ============================================================================

CREATE USER MAPPING IF NOT EXISTS FOR reporting_user SERVER job_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');

CREATE USER MAPPING IF NOT EXISTS FOR reporting_user SERVER user_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');

CREATE USER MAPPING IF NOT EXISTS FOR reporting_user SERVER tracking_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');

CREATE USER MAPPING IF NOT EXISTS FOR reporting_user SERVER accounting_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');

CREATE USER MAPPING IF NOT EXISTS FOR postgres SERVER job_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');

CREATE USER MAPPING IF NOT EXISTS FOR postgres SERVER user_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');

CREATE USER MAPPING IF NOT EXISTS FOR postgres SERVER tracking_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');

CREATE USER MAPPING IF NOT EXISTS FOR postgres SERVER accounting_server
OPTIONS (user 'report_reader', password 'OsR1tH2A20q78sumZO2fR1lc7MTl8LZp');


-- ============================================================================
-- STEP 6: CREATE SCHEMAS AND GRANT PERMISSIONS
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- ============================================================================

CREATE SCHEMA IF NOT EXISTS job_schema;
CREATE SCHEMA IF NOT EXISTS user_schema;
CREATE SCHEMA IF NOT EXISTS tracking_schema;
CREATE SCHEMA IF NOT EXISTS accounting_schema;

GRANT ALL PRIVILEGES ON SCHEMA job_schema TO reporting_user;
GRANT ALL PRIVILEGES ON SCHEMA user_schema TO reporting_user;
GRANT ALL PRIVILEGES ON SCHEMA tracking_schema TO reporting_user;
GRANT ALL PRIVILEGES ON SCHEMA accounting_schema TO reporting_user;
GRANT ALL PRIVILEGES ON SCHEMA public TO reporting_user;

GRANT USAGE ON FOREIGN SERVER job_server TO reporting_user;
GRANT USAGE ON FOREIGN SERVER user_server TO reporting_user;
GRANT USAGE ON FOREIGN SERVER tracking_server TO reporting_user;
GRANT USAGE ON FOREIGN SERVER accounting_server TO reporting_user;


-- ============================================================================
-- STEP 7: CREATE ENUM TYPES
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- Compare with the enum_types results from steps 2A-2D. If production has a type
-- that is missing here, run its generated CREATE TYPE line too. If the values
-- differ, use the production version.
-- ============================================================================

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'accounttypestatusenum') THEN
        CREATE TYPE public.accounttypestatusenum AS ENUM (
            'DELETED',
            'ACTIVE'
        );
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'teamstatusenum') THEN
        CREATE TYPE public.teamstatusenum AS ENUM (
            'DELETED',
            'ACTIVE'
        );
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'locationstatusenum') THEN
        CREATE TYPE public.locationstatusenum AS ENUM (
            'DELETED',
            'ACTIVE'
        );
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'workspacestatusenum') THEN
        CREATE TYPE public.workspacestatusenum AS ENUM (
            'DELETED',
            'ACTIVE'
        );
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_type WHERE typname = 'tenantstatusenum') THEN
        CREATE TYPE public.tenantstatusenum AS ENUM (
            'DELETED',
            'ACTIVE',
            'INACTIVE',
            'NOT_VERIFIED'
        );
    END IF;
END
$$;


-- ============================================================================
-- STEP 8: IMPORT THE FOREIGN TABLES
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- Creates table definitions only; no data is copied.
--   "could not connect to server"  -> wrong host/port, or pg_hba.conf blocks it
--   "type ... does not exist"      -> create that type (step 7), then retry
--   "relation ... already exists"  -> that schema is already imported
-- ============================================================================

IMPORT FOREIGN SCHEMA public FROM SERVER job_server INTO job_schema;
IMPORT FOREIGN SCHEMA public FROM SERVER user_server INTO user_schema;
IMPORT FOREIGN SCHEMA public FROM SERVER tracking_server INTO tracking_schema;
IMPORT FOREIGN SCHEMA public FROM SERVER accounting_server INTO accounting_schema;


-- ============================================================================
-- STEP 9: VERIFY THE FOREIGN TABLES
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- ============================================================================

-- Count imported foreign tables by schema
SELECT 
    foreign_table_schema AS schema_name,
    COUNT(*) AS foreign_table_count
FROM information_schema.foreign_tables
WHERE foreign_table_schema IN ('job_schema', 'user_schema', 'tracking_schema', 'accounting_schema')
GROUP BY foreign_table_schema
ORDER BY foreign_table_schema;

-- Test data access from foreign tables
SELECT COUNT(*) AS job_count FROM job_schema.jobs;
SELECT COUNT(*) AS lead_count FROM job_schema.leads;
SELECT COUNT(*) AS user_count FROM user_schema.users;
SELECT COUNT(*) AS company_count FROM user_schema.companies;
SELECT COUNT(*) AS invoice_count FROM accounting_schema.invoices;
SELECT COUNT(*) AS estimate_count FROM accounting_schema.estimates;


-- ============================================================================
-- STEP 10: CREATE MATERIALIZED VIEWS
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- ============================================================================

-- First open MV/analyze_foreign_tables.sql and run the whole file (much faster views).
-- Then open MV/create_modules.sql in the Query Tool and run the whole file.
-- It also grants reporting_user SELECT on the foreign tables.
-- It uses plain CREATE, so it fails if the views already exist.
-- This is the slow step: it copies the source data into the views.

-- Verify (should return 51)
SELECT COUNT(*) AS mv_count FROM pg_matviews WHERE schemaname = 'public';


-- ============================================================================
-- STEP 11: MAKE REPORTING_USER THE OWNER OF THE MATERIALIZED VIEWS
-- >>> RUN IN QUERY TOOL OF: reporting_db, after step 10
-- Ownership covers both reading and REFRESH; SELECT alone does not allow REFRESH.
-- ============================================================================

RESET ROLE;

GRANT USAGE ON SCHEMA public TO reporting_user;

DO $$
DECLARE
    mv RECORD;
BEGIN
    FOR mv IN
        SELECT schemaname, matviewname
        FROM pg_matviews
        WHERE schemaname = 'public'
          AND matviewowner <> 'reporting_user'
    LOOP
        EXECUTE format(
            'ALTER MATERIALIZED VIEW %I.%I OWNER TO reporting_user',
            mv.schemaname,
            mv.matviewname
        );
    END LOOP;
END $$;


-- ============================================================================
-- STEP 12: CREATE THE SYNC LOG TABLE
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- ============================================================================

-- Open MV/report_sync_logs.sql in the Query Tool and run the whole file.
-- It leaves the session as reporting_user; step 13 starts with RESET ROLE.


-- ============================================================================
-- STEP 13: FINAL CHECK AND APP CONFIGURATION
-- >>> RUN IN QUERY TOOL OF: reporting_db
-- ============================================================================

RESET ROLE;

-- Should return one row: reporting_user | 51
SELECT matviewowner, COUNT(*) AS mv_count
FROM pg_matviews
WHERE schemaname = 'public'
GROUP BY matviewowner;

-- Test read and refresh as the application user
SET ROLE reporting_user;
REFRESH MATERIALIZED VIEW public.mv_user_custom_fields;
SELECT COUNT(*) AS mv_user_count FROM public.mv_users;
SELECT COUNT(*) AS sync_log_count FROM public.report_sync_logs;
RESET ROLE;

-- Then set this in the backend-job-app environment and restart the app:
--   REPORT_DATABASE_URL=postgresql+asyncpg://reporting_user:<password>@<host>:5432/reporting_db
-- URL-encode special characters in the password (for example @ becomes %40).
--
-- To refresh data later, use MV/refresh_modules.sql.
-- MV/run_all_mvs_parallel.sh and MV/refresh_schemas.sql drop and rebuild every view:
-- reports fail while they run. In production, use them only in a maintenance window,
-- then repeat step 11.
