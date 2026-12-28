CREATE MATERIALIZED VIEW public.mv_estimate_secondary_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM accounting_schema.estimate_secondary_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as estimate_id,
    c.workspace_id,
    c.tenant_id,
    ccf.id as customfield_id,
    ccf.label as field_name,
    ccf.field_type,
    ccf.label as field_label,
    ccf.required,
    
    -- All value types (only one will be populated based on field_type)
    ccfv.id,
    ccfv.value,
    ccfv.value_json,
    ccfv.value_date,
    ccfv.value_time,
    ccfv.editor,
    
    -- Selected option values for choice types (single_dropdown, multiple_dropdown, radio, checkbox, tag)
    CASE 
        WHEN ccf.field_type IN ('single_dropdown', 'multiple_dropdown', 'radio', 'checkbox', 'tag') 
        THEN (
            SELECT COALESCE(
                array_agg(ccfo.option ORDER BY ccfo.option),
                ARRAY[]::text[]
            )
            FROM unnest(opts.ids, opts.options) AS ccfo(id, option)
            WHERE (ccfv.value_json::jsonb ? ccfo.id OR ccfv.value_json::jsonb ? ccfo.option)
        )
        ELSE ARRAY[]::text[]
    END as selected_options,
    
    -- Create a unified searchable column including option values
    COALESCE(
        ccfv.value,
        CASE 
            WHEN ccf.field_type IN ('single_dropdown', 'multiple_dropdown', 'radio', 'checkbox', 'tag') 
            THEN (
                SELECT string_agg(ccfo.option, ', ')
                FROM unnest(opts.ids, opts.options) AS ccfo(id, option)
                WHERE (ccfv.value_json::jsonb ? ccfo.id OR ccfv.value_json::jsonb ? ccfo.option)
            )
            ELSE ccfv.value_json::text
        END,
        ccfv.value_date::text,
        ccfv.value_time::text,
        ''
    ) as searchable_value,
    
    -- Metadata
    ccfv.created_at,
    ccfv.updated_at
    
FROM accounting_schema.estimate_secondary_customfield_value ccfv
INNER JOIN accounting_schema.estimate_secondary_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN accounting_schema.estimates c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';


CREATE INDEX idx_mv_estimate_secondary_cf_estimate_id
ON public.mv_estimate_secondary_custom_fields(estimate_id);

CREATE INDEX idx_mv_estimate_secondary_cf_customfield_id
ON public.mv_estimate_secondary_custom_fields(customfield_id);

CREATE INDEX idx_mv_estimate_secondary_cf_tenant_workspace
ON public.mv_estimate_secondary_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_estimate_secondary_cf_field_name
ON public.mv_estimate_secondary_custom_fields(field_name);

CREATE INDEX idx_mv_estimate_secondary_cf_field_type
ON public.mv_estimate_secondary_custom_fields(field_type);

CREATE INDEX idx_mv_estimate_secondary_cf_value
ON public.mv_estimate_secondary_custom_fields(value);

CREATE INDEX idx_mv_estimate_secondary_cf_value_date
ON public.mv_estimate_secondary_custom_fields(value_date);

CREATE INDEX idx_mv_estimate_secondary_cf_searchable_gin
ON public.mv_estimate_secondary_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_estimate_secondary_cf_selected_options_gin
ON public.mv_estimate_secondary_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_estimate_secondary_cf_estimate_secondary_field
ON public.mv_estimate_secondary_custom_fields(estimate_id, field_name);

CREATE INDEX idx_mv_estimate_secondary_cf_workspace_field_value
ON public.mv_estimate_secondary_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_estimate_secondary_cf_unique
ON public.mv_estimate_secondary_custom_fields(estimate_id, customfield_id);
