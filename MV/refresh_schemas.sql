-- ============================================================================
-- Simple full refresh of job_schema + user_schema + tracking_schema + accounting_schema
-- psql only (uses \i). Run from Reports/MV as reporting_user in reporting_db.
-- Prerequisite: `alembic upgrade head` applied on job + user + tracking + accounting DBs.
-- ============================================================================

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

-- Let reporting_user read the freshly imported foreign tables (needed when run as postgres,
-- since some MV files below run `SET ROLE reporting_user`)
DO $$
DECLARE s text;
BEGIN
    FOREACH s IN ARRAY ARRAY['job_schema', 'user_schema', 'tracking_schema', 'accounting_schema']
    LOOP
        EXECUTE format('GRANT USAGE ON SCHEMA %I TO reporting_user', s);
        EXECUTE format('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO reporting_user', s);
    END LOOP;
END $$;

-- Row counts are lost on re-import; without them the joins below can be very slow
-- (needs the owner of the foreign tables)
\i analyze_foreign_tables.sql

-- 3. Recreate MVs (custom fields / aggregates first, main views after)

-- User
\i User/User/custom_field.sql
\i User/User/user.sql
\i User/Company/custom_field.sql
\i User/Company/company.sql
\i User/Contact/custom_field.sql
\i User/Contact/company_custom_field.sql
\i User/Contact/contact.sql

-- Job: Asset
\i Job/Asset/custom_field.sql
\i Job/Asset/asset.sql

-- Job: AMC
\i Job/Amc/custom_field.sql
\i Job/Amc/amc_assets.sql
\i Job/Amc/amc_services.sql
\i Job/Amc/amc.sql

-- Job: Job (lead.sql and task.sql below read mv_job_custom_fields / mv_job_technicians_agg)
\i Job/Job/custom_field.sql
\i Job/Job/add_on_custom_field.sql
\i Job/Job/amc_assets.sql
\i Job/Job/amc_services.sql
\i Job/Job/assets.sql
\i Job/Job/checklist.sql
\i Job/Job/cost_tracking.sql
\i Job/Job/teams.sql
\i Job/Job/technicians.sql
\i Job/Job/time_tracking.sql
\i Job/Job/job.sql

-- lead.sql / deal.sql run `SET ROLE reporting_user`; it must be able to read the MVs built above
GRANT SELECT ON ALL TABLES IN SCHEMA public TO reporting_user;

-- Job: Lead
\i Job/Lead/custom_field.sql
\i Job/Lead/forms.sql
\i Job/Lead/lead.sql

-- Job: Task
\i Job/Task/custom_field.sql
\i Job/Task/forms.sql
\i Job/Task/task.sql

-- Job: Deal
\i Job/Deal/custom_field.sql
\i Job/Deal/forms.sql
\i Job/Deal/deal.sql

-- Tracking
\i Tracking/Visit/custom_field.sql
\i Tracking/Trip/custom_field.sql
\i Tracking/Attandence/custom_field.sql
\i Tracking/Visit/visit.sql
\i Tracking/Trip/trip.sql
\i Tracking/Attandence/attandence.sql

-- Accounting
\i Accounting/Estimate/custom_field.sql
\i Accounting/Estimate/custom_field_summary.sql
\i Accounting/Estimate/custom_field_secondary.sql
\i Accounting/Estimate/estimate.sql
\i Accounting/Invoice/custom_field.sql
\i Accounting/Invoice/custom_field_summary.sql
\i Accounting/Invoice/custom_field_secondary.sql
\i Accounting/Invoice/payments.sql
\i Accounting/Invoice/invoice.sql
\i Accounting/Inventory/custom_field.sql
\i Accounting/Inventory/bundle_products.sql
\i Accounting/Inventory/inventory.sql
