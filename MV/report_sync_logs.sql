-- Run once in reporting_db
SET ROLE reporting_user;

CREATE TABLE IF NOT EXISTS public.report_sync_logs (
    id            bigserial PRIMARY KEY,
    sync_id       uuid NOT NULL,           -- groups the rows of one sync request
    tenant_id     uuid NOT NULL,           -- who requested the sync
    workspace_id  uuid NOT NULL,
    user_id       uuid NOT NULL,
    module_name   varchar(255) NOT NULL,
    view_name     varchar(255) NOT NULL,
    status        varchar(20) NOT NULL,    -- pending | running | success | failed | skipped
    error         text,
    created_at    timestamptz NOT NULL DEFAULT now(),
    started_at    timestamptz,
    finished_at   timestamptz
);

CREATE INDEX IF NOT EXISTS idx_report_sync_logs_tenant
ON public.report_sync_logs (tenant_id, workspace_id, id DESC);

CREATE INDEX IF NOT EXISTS idx_report_sync_logs_sync_id
ON public.report_sync_logs (sync_id);
