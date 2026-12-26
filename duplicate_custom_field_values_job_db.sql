-- Duplicate custom field values in the JOB database.
-- A duplicate = more than one ACTIVE row for the same record and the same field.
--
-- Read-only: changes nothing. Can run on the replica.
--   psql "$JOB_DATABASE_URL" -f duplicate_custom_field_values_job_db.sql > duplicates_job.txt
--
-- It reads every value table once, so run it at a quiet time. It stops by itself
-- after 5 minutes per query. The results hold only IDs and counts, no customer values.

\set ON_ERROR_STOP on
BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '5min';

-- Query 1: totals for each table
--   duplicated_fields : record + field pairs that have more than one active row
--   extra_rows        : rows a clean-up would mark as deleted (all but the newest)
--   conflicting       : pairs whose rows hold DIFFERENT values, so screens may disagree
--   newest_duplicate  : when the latest one was created (recent = still happening)
\echo '1. Totals per table'
WITH dup AS (
    SELECT 'acknowledgement_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM acknowledgement_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'amc_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM amc_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'asset_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM asset_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'checklist_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM checklist_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'deal_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM deal_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'deal_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM deal_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'followup_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM followup_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_add_on_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_add_on_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_checklist_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_checklist_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'lead_booking_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM lead_booking_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'lead_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM lead_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'lead_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM lead_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'task_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM task_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'task_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM task_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
)
SELECT t.table_name,
       count(d.entity_id)                                AS duplicated_fields,
       coalesce(sum(d.active_rows - 1), 0)               AS extra_rows,
       count(*) FILTER (WHERE d.different_values > 1)    AS conflicting,
       max(d.newest_row)                                 AS newest_duplicate
FROM (VALUES
        ('acknowledgement_customfield_value'),
        ('amc_customfield_value'),
        ('asset_customfield_value'),
        ('checklist_customfield_value'),
        ('deal_customfield_value'),
        ('deal_form_customfield_value'),
        ('followup_customfield_value'),
        ('job_add_on_customfield_value'),
        ('job_checklist_customfield_value'),
        ('job_customfield_value'),
        ('job_form_customfield_value'),
        ('lead_booking_form_customfield_value'),
        ('lead_customfield_value'),
        ('lead_form_customfield_value'),
        ('task_customfield_value'),
        ('task_form_customfield_value')
     ) AS t(table_name)
LEFT JOIN dup d USING (table_name)
GROUP BY t.table_name
ORDER BY extra_rows DESC, t.table_name;

-- Query 2: the latest 200 duplicates, to trace which screen or job created them
\echo '2. Latest 200 duplicates'
WITH dup AS (
    SELECT 'acknowledgement_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM acknowledgement_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'amc_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM amc_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'asset_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM asset_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'checklist_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM checklist_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'deal_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM deal_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'deal_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM deal_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'followup_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM followup_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_add_on_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_add_on_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_checklist_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_checklist_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'job_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM job_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'lead_booking_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM lead_booking_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'lead_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM lead_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'lead_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM lead_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'task_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM task_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
    UNION ALL
    SELECT 'task_form_customfield_value' AS table_name, entity_id, customfield_id,
           count(*) AS active_rows,
           count(DISTINCT jsonb_build_array(value, CASE WHEN value_json::text = 'null' THEN NULL ELSE value_json::jsonb END, value_date, value_time)) AS different_values,
           max(created_at) AS newest_row
    FROM task_form_customfield_value
    WHERE status = 'active'
    GROUP BY entity_id, customfield_id
    HAVING count(*) > 1
)
SELECT table_name, entity_id, customfield_id, active_rows, different_values, newest_row
FROM dup
ORDER BY newest_row DESC NULLS LAST
LIMIT 200;

ROLLBACK;
