-- ============================================================================
-- Simple full refresh of tracking_schema + accounting_schema
-- psql only (uses \i). Run from Reports/MV as reporting_user in reporting_db.
-- Prerequisite: `alembic upgrade head` applied on tracking + accounting DBs.
-- ============================================================================

-- 1. Drop all foreign tables in both schemas (CASCADE removes the MVs on them:
--    Tracking, Accounting, and Job's mv_amc_services_agg / mv_job_amc_services_agg
--    + mv_amcs / mv_jobs, which read accounting_schema.inventory_items)
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT foreign_table_schema AS s, foreign_table_name AS t
             FROM information_schema.foreign_tables
             WHERE foreign_table_schema IN ('tracking_schema', 'accounting_schema')
    LOOP
        EXECUTE format('DROP FOREIGN TABLE IF EXISTS %I.%I CASCADE', r.s, r.t);
    END LOOP;
END $$;

-- 2. Import the complete schemas (all tables, new columns included)
IMPORT FOREIGN SCHEMA public FROM SERVER tracking_server   INTO tracking_schema;
IMPORT FOREIGN SCHEMA public FROM SERVER accounting_server INTO accounting_schema;

SELECT foreign_table_schema, count(*) AS tables
FROM information_schema.foreign_tables
WHERE foreign_table_schema IN ('tracking_schema', 'accounting_schema')
GROUP BY 1;

-- 3. Recreate MVs (custom fields / aggregates first, main views after)
-- Job: only the two that read accounting_schema.inventory_items, plus their parents
\i Job/Amc/amc_services.sql
\i Job/Amc/amc.sql
\i Job/Job/amc_services.sql
\i Job/Job/job.sql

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

-- Job: Deal (reads job_schema only; run after Job foreign tables include the deal tables)
\i Job/Deal/custom_field.sql
\i Job/Deal/forms.sql
\i Job/Deal/deal.sql
