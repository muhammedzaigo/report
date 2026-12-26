-- Custom field values wrongly removed by the media delete bug (user database).
-- READ ONLY: every query runs in a read-only transaction. Safe on the replica.
--
-- The bug (4 Sep 2026 until the fix is deployed): deleting a file matched custom field
-- values of every tenant by file name, and also plain text values such as "pdf".
--
--   psql "$DATABASE_URL" -f wrongly_deleted_media_user_db.sql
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
-- The deleting user's tenant comes from the users table.
BEGIN TRANSACTION READ ONLY;
SET LOCAL statement_timeout = '5min';

WITH logged AS (
    SELECT 'contact' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.contact_customfield_value_log l
      JOIN contact_customfield_value v ON v.id = l.row_id
      JOIN contact_customfield f ON f.id = v.customfield_id
      JOIN contacts o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'company' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.company_customfield_value_log l
      JOIN company_customfield_value v ON v.id = l.row_id
      JOIN company_customfield f ON f.id = v.customfield_id
      JOIN companies o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'company contact' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.company_contact_customfield_value_log l
      JOIN company_contact_customfield_value v ON v.id = l.row_id
      JOIN company_contact_customfield f ON f.id = v.customfield_id
      JOIN contacts o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'company location' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.company_location_location_customfield_value_log l
      JOIN company_location_location_customfield_value v ON v.id = l.row_id
      JOIN company_location_customfield f ON f.id = v.customfield_id
      JOIN company_locations o ON o.id = v.entity_id
     WHERE l.action = 'U'
    UNION ALL
    SELECT 'user' AS module, l.id AS log_id, l.row_id, l.changed_by, l.changed_at, l.request_id,
           l.source, l.changes, l.old_values, v.entity_id, v.status, f.label, f.field_type, o.tenant_id
      FROM audit.user_customfield_value_log l
      JOIN user_customfield_value v ON v.id = l.row_id
      JOIN user_customfield f ON f.id = v.customfield_id
      JOIN users o ON o.id = v.entity_id
     WHERE l.action = 'U'
), media_deletes AS (
    SELECT *,
           COALESCE(request_id::text, changed_by::text || changed_at::text, changed_at::text) AS request_key
      FROM logged
     WHERE source LIKE 'api:DELETE %/media%'
        -- Logged before the source was recorded
        OR (source IS NULL AND changes ->> 'deleted_at' IS NOT NULL)
), actors AS (
    SELECT id AS user_id, tenant_id FROM users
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
    SELECT 'contact' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM contact_customfield_value v
      JOIN contact_customfield f ON f.id = v.customfield_id
      JOIN contacts o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'company' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM company_customfield_value v
      JOIN company_customfield f ON f.id = v.customfield_id
      JOIN companies o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'company contact' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM company_contact_customfield_value v
      JOIN company_contact_customfield f ON f.id = v.customfield_id
      JOIN contacts o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'company location' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM company_location_location_customfield_value v
      JOIN company_location_customfield f ON f.id = v.customfield_id
      JOIN company_locations o ON o.id = v.entity_id
     WHERE v.status = 'deleted' AND v.value IS NULL AND v.deleted_at >= '2026-09-04'
    UNION ALL
    SELECT 'user' AS module, v.id AS row_id, v.entity_id, v.deleted_at, f.label, f.field_type, o.tenant_id
      FROM user_customfield_value v
      JOIN user_customfield f ON f.id = v.customfield_id
      JOIN users o ON o.id = v.entity_id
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
