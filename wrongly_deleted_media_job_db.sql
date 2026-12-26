-- Custom field values wrongly removed by the media delete bug (job database).
-- READ ONLY: every query runs in a read-only transaction. Safe on the replica.
--
-- The bug (4 Sep 2026 until the fix is deployed): deleting a file matched custom field
-- values of every tenant by file name, and also plain text values such as "pdf".
--
--   psql "$DATABASE_URL" -f wrongly_deleted_media_job_db.sql
--
-- Query 1 needs the audit log (AUDIT=true). It shows the old values, but only goes back
-- as far as the log is kept (90 days by default). If it fails with "relation audit...
-- does not exist", use query 2 only.
-- Query 2 needs no audit log and covers the whole period, but finds less.


-- ---------------------------------------------------------------------------
-- Query 1: from the audit log, with the old values
-- ---------------------------------------------------------------------------
-- reason:
--   other tenant        the user who deleted it belongs to another tenant
--   mixed tenants       that user's tenant is unknown, but the same request changed
--                       values of several tenants: at least one of them is wrong
--   not a file field    a text (or other) value was cleared
-- deleted_by_tenant is worked out from the records that user created; it is empty if
-- they created none. Check it against users.tenant_id in the user database.
BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '5min';

WITH logged AS (
    SELECT 'job' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.job_customfield_value_log l
      JOIN job_customfield_value v ON v.id = l.row_id
      JOIN job_customfield f ON f.id = v.customfield_id
      JOIN jobs o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'amc' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.amc_customfield_value_log l
      JOIN amc_customfield_value v ON v.id = l.row_id
      JOIN amc_customfield f ON f.id = v.customfield_id
      JOIN amcs o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'asset' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.asset_customfield_value_log l
      JOIN asset_customfield_value v ON v.id = l.row_id
      JOIN asset_customfield f ON f.id = v.customfield_id
      JOIN assets o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'lead' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.lead_customfield_value_log l
      JOIN lead_customfield_value v ON v.id = l.row_id
      JOIN lead_customfield f ON f.id = v.customfield_id
      JOIN leads o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'deal' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.deal_customfield_value_log l
      JOIN deal_customfield_value v ON v.id = l.row_id
      JOIN deal_customfield f ON f.id = v.customfield_id
      JOIN deals o ON o.id = v.entity_id
     WHERE l.action = 'U'
), media_deletes AS (
    SELECT *,
           COALESCE(request_id::text, changed_by::text || changed_at::text, changed_at::text) AS request_key
      FROM logged
     WHERE source LIKE 'api:DELETE %/media%'
        -- Logged before the source was recorded
        OR (source IS NULL AND changes ->> 'deleted_at' IS NOT NULL)
), actors AS (
    -- Users are in the user database, so take the tenant they created most records in
    SELECT DISTINCT ON (created_by) created_by AS user_id, tenant_id
      FROM (
        SELECT created_by, tenant_id FROM jobs
        UNION ALL SELECT created_by, tenant_id FROM amcs
        UNION ALL SELECT created_by, tenant_id FROM assets
        UNION ALL SELECT created_by, tenant_id FROM leads
        UNION ALL SELECT created_by, tenant_id FROM deals
      ) created
     WHERE created_by IN (SELECT changed_by FROM media_deletes)
     GROUP BY created_by, tenant_id
     ORDER BY created_by, count(*) DESC
), requests AS (
    SELECT request_key, count(DISTINCT tenant_id) AS tenants
      FROM media_deletes
     GROUP BY request_key
), checked AS (
    SELECT d.*, a.tenant_id AS deleted_by_tenant,
           CASE
               WHEN a.tenant_id <> d.tenant_id THEN 'other tenant'
               WHEN a.tenant_id IS NULL AND r.tenants > 1 THEN 'mixed tenants'
               WHEN d.field_type NOT IN ('file', 'image', 'multiple_file', 'multiple_image')
                   THEN 'not a file field'
           END AS reason
      FROM media_deletes d
      JOIN requests r USING (request_key)
      LEFT JOIN actors a ON a.user_id = d.changed_by
)
SELECT reason,
       changed_at AS deleted_at,
       tenant_id AS affected_tenant,
       module,
       entity_id AS record_id,
       label AS field,
       field_type,
       old_values ->> 'value' AS old_value,
       old_values -> 'value_json' AS old_files,      -- files before the delete
       changes -> 'value_json' AS remaining_files,   -- files after it
       status AS status_now,
       deleted_by_tenant,
       changed_by AS deleted_by_user,
       source,
       row_id AS value_id,
       log_id
  FROM checked
 WHERE reason IS NOT NULL
 ORDER BY changed_at DESC, affected_tenant;

ROLLBACK;


-- ---------------------------------------------------------------------------
-- Query 2: without the audit log
-- ---------------------------------------------------------------------------
-- One delete request gives every value it removes exactly the same deleted_at, so the
-- same time in several tenants means the bug. It can't tell which of those tenants made
-- the delete, and the old value is gone.
-- "possible: not a file field" also contains values that were deleted normally while
-- empty.
-- Not found: a delete that only removed values of one other tenant, and files removed
-- from a field that still has other files.
BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '5min';

WITH deleted AS (
    SELECT 'job' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM job_customfield_value v
      JOIN job_customfield f ON f.id = v.customfield_id
      JOIN jobs o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'amc' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM amc_customfield_value v
      JOIN amc_customfield f ON f.id = v.customfield_id
      JOIN amcs o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'asset' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM asset_customfield_value v
      JOIN asset_customfield f ON f.id = v.customfield_id
      JOIN assets o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'lead' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM lead_customfield_value v
      JOIN lead_customfield f ON f.id = v.customfield_id
      JOIN leads o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'deal' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM deal_customfield_value v
      JOIN deal_customfield f ON f.id = v.customfield_id
      JOIN deals o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
), requests AS (
    SELECT deleted_at, count(DISTINCT tenant_id) AS tenants
      FROM deleted
     GROUP BY deleted_at
)
SELECT CASE WHEN r.tenants > 1 THEN 'mixed tenants'
            ELSE 'possible: not a file field' END AS reason,
       d.deleted_at,
       r.tenants AS tenants_in_request,
       d.tenant_id AS affected_tenant,
       d.module,
       d.entity_id AS record_id,
       d.label AS field,
       d.field_type,
       d.row_id AS value_id
  FROM deleted d
  JOIN requests r USING (deleted_at)
 WHERE r.tenants > 1
    OR d.field_type NOT IN ('file', 'image', 'multiple_file', 'multiple_image')
 ORDER BY r.tenants DESC, d.deleted_at DESC, d.tenant_id;

ROLLBACK;
