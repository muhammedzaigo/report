-- ============================================================================
-- Create report materialized views, module by module. Runs directly in pgAdmin
-- (no \i). Generated from the files under Reports/MV; regenerate if they change.
--
-- Prerequisite: foreign tables already imported (job_schema, user_schema,
-- tracking_schema, accounting_schema) and reporting_user can read them.
--
-- Run analyze_foreign_tables.sql first, otherwise some views can be very slow.
--
-- Use: run the whole file, or select ONE module section and press F5.
-- Order matters: LEAD and TASK need the JOB section run first.
-- Plain CREATE (not IF NOT EXISTS): a module whose views already exist will
-- error; drop those views first if you are rebuilding.
-- ============================================================================


-- ---- Preflight: lets reporting_user (used by the LEAD/DEAL files via SET ROLE) work ----
RESET ROLE;
GRANT USAGE, CREATE ON SCHEMA public TO reporting_user;
DO $$
DECLARE s text;
BEGIN
    FOREACH s IN ARRAY ARRAY['job_schema','user_schema','tracking_schema','accounting_schema'] LOOP
        EXECUTE format('GRANT USAGE ON SCHEMA %I TO reporting_user', s);
        EXECUTE format('GRANT SELECT ON ALL TABLES IN SCHEMA %I TO reporting_user', s);
    END LOOP;
END $$;


-- ==========================================================================
-- MODULE: USER
-- ==========================================================================

-- ---- User/User/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_user_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM user_schema.user_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as user_id,
    u.tenant_id,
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
    
FROM user_schema.user_customfield_value ccfv
INNER JOIN user_schema.user_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN user_schema.users u
    ON ccfv.entity_id = u.id
    AND u.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';

-- Indexes for custom fields
CREATE INDEX idx_mv_cf_user_id ON public.mv_user_custom_fields(user_id);
CREATE INDEX idx_mv_cf_user_tenant ON public.mv_user_custom_fields(tenant_id);
CREATE INDEX idx_mv_cf_user_customfield_id ON public.mv_user_custom_fields(customfield_id);
CREATE INDEX idx_mv_cf_user_field_name ON public.mv_user_custom_fields(field_name);
CREATE INDEX idx_mv_cf_user_field_type ON public.mv_user_custom_fields(field_type);
CREATE INDEX idx_mv_cf_user_value ON public.mv_user_custom_fields(value);
CREATE INDEX idx_mv_cf_user_value_date ON public.mv_user_custom_fields(value_date);
CREATE INDEX idx_mv_cf_user_searchable_gin ON public.mv_user_custom_fields 
    USING gin(to_tsvector('simple', searchable_value));
CREATE INDEX idx_mv_cf_user_selected_options_gin ON public.mv_user_custom_fields 
    USING gin(selected_options);

-- Composite indexes for common query patterns
CREATE INDEX idx_mv_cf_user_field ON public.mv_user_custom_fields(user_id, field_name);
CREATE INDEX idx_mv_cf_user_tenant_field_value ON public.mv_user_custom_fields(tenant_id, field_name, value);

-- ---- User/User/user.sql ----
CREATE MATERIALIZED VIEW public.mv_users AS
SELECT
    u.id,
    u.name,
    u.email,
    u.user_name,
    u.country_code,
    u.phone_number,
    u.image,
    u.designation,
    u.is_account_owner,
    u.user_type,
    u.sales_target,
    u.service_target,

    u.account_type_id,
    at.name AS account_type_name,

    u.status,
    u.created_at,
    u.updated_at,
    u.created_by,
    u.updated_by,
    u.tenant_id,
    u.reporting_manager_id,

    cu.name AS created_by_name,
    uu.name AS updated_by_name,
    rmu.name AS reporting_manager_name,

    /* -------- Workspaces -------- */
    COALESCE(
        array_agg(DISTINCT w.id::text)
        FILTER (WHERE w.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS workspace_ids,

	string_agg(
        DISTINCT w.name,
        ', '
        ORDER BY w.name
    ) AS workspace_names,

    /* -------- Tags -------- */
    COALESCE(
        array_agg(DISTINCT ut.tag ORDER BY ut.tag)
        FILTER (WHERE ut.tag IS NOT NULL),
        ARRAY[]::text[]
    ) AS tags,

    /* -------- Locations -------- */
    COALESCE(
        array_agg(DISTINCT l.id::text)
        FILTER (WHERE l.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS location_ids,


	string_agg(
        DISTINCT l.name,
        ', '
        ORDER BY l.name
    ) AS location_names,

    MAX(CASE WHEN ula.is_primary THEN l.id::text END) AS primary_location_id,
    MAX(CASE WHEN ula.is_primary THEN l.name END) AS primary_location_name,

    /* -------- Teams -------- */
    COALESCE(
        array_agg(DISTINCT t.id::text)
        FILTER (WHERE t.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS team_ids,

	string_agg(
        DISTINCT t.name,
        ', '
        ORDER BY t.name
    ) AS team_names,
	
    COALESCE(
        jsonb_agg(
            DISTINCT jsonb_build_object(
                'team_id', t.id,
                'team_name', t.name,
                'workspace_id', uta.workspace_id,
                'account_type', uta.account_type
            )
        ) FILTER (WHERE t.id IS NOT NULL),
        '[]'::jsonb
    ) AS teams,

    /* -------- Custom Fields -------- */
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM user_schema.users u

/* ---------- Workspace ---------- */
LEFT JOIN user_schema.user_workspace_association uwa
    ON uwa.user_id = u.id

LEFT JOIN user_schema.workspaces w
    ON w.id = uwa.workspace_id

/* ---------- Tags ---------- */
LEFT JOIN user_schema.user_tags ut
    ON ut.user_id = u.id
   AND ut.status = 'active'

/* ---------- Locations ---------- */
LEFT JOIN user_schema.user_location_association ula
    ON ula.user_id = u.id
   AND ula.workspace_id = uwa.workspace_id

LEFT JOIN user_schema.locations l
    ON l.id = ula.location_id
   AND l.status = 'ACTIVE'

/* ---------- Teams ---------- */
LEFT JOIN user_schema.user_team_association uta
    ON uta.user_id = u.id
   AND uta.workspace_id = uwa.workspace_id

LEFT JOIN user_schema.teams t
    ON t.id = uta.team_id
   AND t.status = 'ACTIVE'

/* ---------- Metadata ---------- */
LEFT JOIN user_schema.users cu ON cu.id = u.created_by
LEFT JOIN user_schema.users uu ON uu.id = u.updated_by
LEFT JOIN user_schema.users rmu ON rmu.id = u.reporting_manager_id
LEFT JOIN user_schema.account_types at ON at.id = u.account_type_id

/* ---------- Custom Fields ---------- */
LEFT JOIN LATERAL (
    SELECT jsonb_agg(
        jsonb_build_object(
            'id', cf.id,
            'customfield_id', cf.customfield_id,
            'field_name', cf.field_name,
            'field_label', cf.field_label,
            'field_type', cf.field_type,
            'required', cf.required,
            'value', cf.value,
            'value_json', cf.value_json,
            'value_date', cf.value_date,
            'value_time', cf.value_time,
            'editor', cf.editor,
            'selected_options', cf.selected_options,
            'searchable_value', cf.searchable_value
        )
    ) AS custom_fields
    FROM public.mv_user_custom_fields cf
    WHERE cf.user_id = u.id
      AND cf.tenant_id = u.tenant_id
) cf_agg ON true

WHERE u.status NOT IN ('deleted', 'draft')

GROUP BY
    u.id,
    u.name,
    u.email,
    u.user_name,
    u.country_code,
    u.phone_number,
    u.image,
    u.designation,
    u.is_account_owner,
    u.user_type,
    u.sales_target,
    u.service_target,
    u.reporting_manager_id,
    u.account_type_id,
    at.name,
    u.status,
    u.created_at,
    u.updated_at,
    u.created_by,
    u.updated_by,
    u.tenant_id,
    cu.name,
    uu.name,
    rmu.name,
    cf_agg.custom_fields;


-- ==========================================================================
-- MODULE: COMPANY
-- ==========================================================================

-- ---- User/Company/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_company_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM user_schema.company_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as company_id,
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
    
FROM user_schema.company_customfield_value ccfv
INNER JOIN user_schema.company_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN user_schema.companies c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';

-- Indexes for custom fields
CREATE INDEX idx_mv_cf_company_id ON public.mv_company_custom_fields(company_id);
CREATE INDEX idx_mv_cf_company_tenant_workspace ON public.mv_company_custom_fields(tenant_id, workspace_id);
CREATE INDEX idx_mv_cf_company_customfield_id ON public.mv_company_custom_fields(customfield_id);
CREATE INDEX idx_mv_cf__companyfield_name ON public.mv_company_custom_fields(field_name);
CREATE INDEX idx_mv_cf_company_field_type ON public.mv_company_custom_fields(field_type);
CREATE INDEX idx_mv_cf_company_value ON public.mv_company_custom_fields(value);
CREATE INDEX idx_mv_cf_company_value_date ON public.mv_company_custom_fields(value_date);
CREATE INDEX idx_mv_cf_company_searchable_gin ON public.mv_company_custom_fields 
    USING gin(to_tsvector('simple', searchable_value));
CREATE INDEX idx_mv_cf_company_selected_options_gin ON public.mv_company_custom_fields 
    USING gin(selected_options);

-- Composite indexes for common query patterns
CREATE INDEX idx_mv_cf_company_field ON public.mv_company_custom_fields(company_id, field_name);
CREATE INDEX idx_mv_cf_company_workspace_field_value ON public.mv_company_custom_fields(workspace_id, field_name, value);

-- ---- User/Company/company.sql ----
CREATE MATERIALIZED VIEW public.mv_companies AS
SELECT 
    c.id,
    c.company_id,
    c.lead_id,
    c.name,
    c.email,
    c.tax_number,
    c.website,
    c.status,
    c.opening_balance,
    c.credit,
    c.debit,  

    c.created_at,
    c.updated_at,
    c.created_by,
    c.updated_by,
    c.workspace_id,
    c.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,
    
    -- Phone numbers
    COALESCE(
        array_agg(DISTINCT
            CASE
                WHEN cp.country_code IS NOT NULL AND cp.country_code <> ''
                THEN cp.country_code || ' ' || COALESCE(cp.phone_number, '')
                ELSE cp.phone_number
            END
        ) FILTER (WHERE cp.id IS NOT NULL AND cp.phone_number IS NOT NULL),
        ARRAY[]::text[]
    ) AS phone_no,
    
    -- Tags
    COALESCE(
        array_agg(DISTINCT ct.tag ORDER BY ct.tag)
        FILTER (WHERE ct.tag IS NOT NULL),
        ARRAY[]::text[]
    ) AS tags,
    
    -- Locations
    COALESCE(
        array_agg(cl.id::text) FILTER (WHERE cl.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS locations_ids,
    COALESCE(
        jsonb_agg(DISTINCT jsonb_build_object(
            'id', cl.id,
            'name', cl.name
        )) FILTER (WHERE cl.id IS NOT NULL),
        '[]'::jsonb
    ) AS locations,

    COALESCE(
        array_agg(DISTINCT conts.id::text) FILTER (WHERE conts.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS conts_ids,
    string_agg(
        DISTINCT conts.name,
        ', '
        ORDER BY conts.name
    ) AS contact_names,
    COALESCE(
        jsonb_agg(DISTINCT jsonb_build_object(
            'id', conts.id,
            'name', conts.name
        )) FILTER (WHERE conts.id IS NOT NULL),
        '[]'::jsonb
    ) AS contacts,

    -- Associate Users
    COALESCE(
        array_agg(DISTINCT cau_user.id::text) FILTER (WHERE cau_user.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS associate_user_ids,
    string_agg(
        DISTINCT cau_user.name,
        ', '
        ORDER BY cau_user.name
    ) AS associate_user_names,
    COALESCE(
        jsonb_agg(DISTINCT jsonb_build_object(
            'id', cau_user.id,
            'name', cau_user.name
        )) FILTER (WHERE cau_user.id IS NOT NULL),
        '[]'::jsonb
    ) AS associate_users,
    
    -- Custom Fields from lateral join
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM user_schema.companies c
LEFT JOIN user_schema.company_phone_no cp 
    ON c.id = cp.company_id AND cp.status = 'active'
LEFT JOIN user_schema.company_tags ct 
    ON c.id = ct.company_id AND ct.status = 'active'
LEFT JOIN user_schema.company_locations cl 
    ON c.id = cl.company_id AND cl.status = 'active'
LEFT JOIN user_schema.contacts conts
    ON c.id = conts.company_id AND conts.status = 'active'
LEFT JOIN user_schema.company_associate_users cau 
    ON c.id = cau.company_id AND cau.status = 'active'
LEFT JOIN user_schema.users cau_user 
    ON cau.user_id = cau_user.id

LEFT JOIN user_schema.users created_user 
    ON c.created_by = created_user.id
LEFT JOIN user_schema.users updated_user 
    ON c.updated_by = updated_user.id
LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cf.id,
        'customfield_id', cf.customfield_id,
        'field_name', cf.field_name,
        'field_label', cf.field_label,
        'field_type', cf.field_type,
        'required', cf.required,
        'value', cf.value,
        'value_json', cf.value_json,
        'value_date', cf.value_date,
        'value_time', cf.value_time,
        'editor', cf.editor,
        'selected_options', cf.selected_options,
        'searchable_value', cf.searchable_value
    )) AS custom_fields
    FROM public.mv_company_custom_fields cf
    WHERE cf.company_id = c.id
        AND cf.tenant_id = c.tenant_id
        AND cf.workspace_id = c.workspace_id
) cf_agg ON true

WHERE c.status NOT IN ('deleted', 'draft')
GROUP BY
    c.id,
    c.company_id,
    c.lead_id,
    c.name,
    c.email,
    c.tax_number,
    c.website,
    c.status,
    c.opening_balance,
    c.credit,
    c.debit,  
    c.created_at,
    c.updated_at,
    c.created_by,
    c.updated_by,
    c.workspace_id,
    c.tenant_id,
    created_user.name,
    updated_user.name,
	cf_agg.custom_fields;


-- ==========================================================================
-- MODULE: CONTACT
-- ==========================================================================

-- ---- User/Contact/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_contact_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM user_schema.contact_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as contact_id,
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
    
FROM user_schema.contact_customfield_value ccfv
INNER JOIN user_schema.contact_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN user_schema.contacts c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';

-- Indexes for custom fields
CREATE INDEX idx_mv_cf_contact_id ON public.mv_contact_custom_fields(contact_id);
CREATE INDEX idx_mv_cf_tenant_workspace ON public.mv_contact_custom_fields(tenant_id, workspace_id);
CREATE INDEX idx_mv_cf_customfield_id ON public.mv_contact_custom_fields(customfield_id);
CREATE INDEX idx_mv_cf_field_name ON public.mv_contact_custom_fields(field_name);
CREATE INDEX idx_mv_cf_field_type ON public.mv_contact_custom_fields(field_type);
CREATE INDEX idx_mv_cf_value ON public.mv_contact_custom_fields(value);
CREATE INDEX idx_mv_cf_value_date ON public.mv_contact_custom_fields(value_date);
CREATE INDEX idx_mv_cf_searchable_gin ON public.mv_contact_custom_fields 
    USING gin(to_tsvector('simple', searchable_value));
CREATE INDEX idx_mv_cf_selected_options_gin ON public.mv_contact_custom_fields 
    USING gin(selected_options);

-- Composite indexes for common query patterns
CREATE INDEX idx_mv_cf_contact_field ON public.mv_contact_custom_fields(contact_id, field_name);
CREATE INDEX idx_mv_cf_workspace_field_value ON public.mv_contact_custom_fields(workspace_id, field_name, value);

-- ---- User/Contact/company_custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_company_contact_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM user_schema.company_contact_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as contact_id,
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
    
FROM user_schema.company_contact_customfield_value ccfv
INNER JOIN user_schema.company_contact_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN user_schema.contacts c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';

-- Indexes for custom fields
CREATE INDEX idx_mv_cf_company_contact_id ON public.mv_company_contact_custom_fields(contact_id);
CREATE INDEX idx_mv_cf_company_contact_tenant_workspace ON public.mv_company_contact_custom_fields(tenant_id, workspace_id);
CREATE INDEX idx_mv_cf_company_contact_customfield_id ON public.mv_company_contact_custom_fields(customfield_id);
CREATE INDEX idx_mv_cf_company_contact_field_name ON public.mv_company_contact_custom_fields(field_name);
CREATE INDEX idx_mv_cf_company_contact_field_type ON public.mv_company_contact_custom_fields(field_type);
CREATE INDEX idx_mv_cf_company_contact_value ON public.mv_company_contact_custom_fields(value);
CREATE INDEX idx_mv_cf_company_contact_value_date ON public.mv_company_contact_custom_fields(value_date);
CREATE INDEX idx_mv_cf_company_contact_searchable_gin ON public.mv_company_contact_custom_fields 
    USING gin(to_tsvector('simple', searchable_value));
CREATE INDEX idx_mv_cf_company_contact_selected_options_gin ON public.mv_company_contact_custom_fields 
    USING gin(selected_options);

-- Composite indexes for common query patterns
CREATE INDEX idx_mv_cf_company_contact_field ON public.mv_company_contact_custom_fields(contact_id, field_name);
CREATE INDEX idx_mv_cf_company_contact_workspace_field_value ON public.mv_company_contact_custom_fields(workspace_id, field_name, value);

-- ---- User/Contact/contact.sql ----
CREATE MATERIALIZED VIEW public.mv_contacts AS
SELECT 
    c.id,
    c.contact_id,
    c.name,
    c.email,
    c.tax_number,
    c.status,
    c.opening_balance,
    c.credit,
    c.debit,    

    c.created_at,
    c.updated_at,
    c.created_by,
    c.updated_by,
    c.workspace_id,
    c.tenant_id,
    c.company_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,
    
    -- Phone numbers
    COALESCE(
        array_agg(DISTINCT
            CASE
                WHEN cp.country_code IS NOT NULL AND cp.country_code <> ''
                THEN cp.country_code || ' ' || COALESCE(cp.phone_number, '')
                ELSE cp.phone_number
            END
        ) FILTER (WHERE cp.id IS NOT NULL AND cp.phone_number IS NOT NULL),
        ARRAY[]::text[]
    ) AS phone_no,
    
    -- Tags
    COALESCE(
        array_agg(DISTINCT ct.tag ORDER BY ct.tag)
        FILTER (WHERE ct.tag IS NOT NULL),
        ARRAY[]::text[]
    ) AS tags,
    
    -- Locations
    COALESCE(
        array_agg(DISTINCT cl.id::text) FILTER (WHERE cl.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS locations_ids,
    COALESCE(
        jsonb_agg(DISTINCT jsonb_build_object(
            'id', cl.id,
            'name', cl.name
        )) FILTER (WHERE cl.id IS NOT NULL),
        '[]'::jsonb
    ) AS locations,
    
    -- Associate Users
    COALESCE(
        array_agg(DISTINCT cau_user.id::text) FILTER (WHERE cau_user.id IS NOT NULL),
        ARRAY[]::text[]
    ) AS associate_user_ids,
    string_agg(
        DISTINCT cau_user.name,
        ', '
        ORDER BY cau_user.name
    ) AS associate_user_names,
    COALESCE(
        jsonb_agg(DISTINCT jsonb_build_object(
            'id', cau_user.id,
            'name', cau_user.name
        )) FILTER (WHERE cau_user.id IS NOT NULL),
        '[]'::jsonb
    ) AS associate_users,
    
    -- Custom Fields from lateral join
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields,
    COALESCE(cc_agg.custom_fields, '[]'::jsonb) AS company_custom_fields
    
FROM user_schema.contacts c
LEFT JOIN user_schema.contact_phone_no cp 
    ON c.id = cp.contact_id AND cp.status = 'active'
LEFT JOIN user_schema.contact_tags ct 
    ON c.id = ct.contact_id AND ct.status = 'active'
LEFT JOIN user_schema.contact_locations cl 
    ON c.id = cl.contact_id AND cl.status = 'active'
LEFT JOIN user_schema.contact_associate_users cau 
    ON c.id = cau.contact_id AND cau.status = 'active'
LEFT JOIN user_schema.users cau_user 
    ON cau.user_id = cau_user.id
LEFT JOIN user_schema.users created_user 
    ON c.created_by = created_user.id
LEFT JOIN user_schema.users updated_user 
    ON c.updated_by = updated_user.id
LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cf.id,
        'customfield_id', cf.customfield_id,
        'field_name', cf.field_name,
        'field_label', cf.field_label,
        'field_type', cf.field_type,
        'required', cf.required,
        'value', cf.value,
        'value_json', cf.value_json,
        'value_date', cf.value_date,
        'value_time', cf.value_time,
        'editor', cf.editor,
        'selected_options', cf.selected_options,
        'searchable_value', cf.searchable_value
    )) AS custom_fields
    FROM public.mv_contact_custom_fields cf
    WHERE cf.contact_id = c.id
        AND cf.tenant_id = c.tenant_id
        AND cf.workspace_id = c.workspace_id
) cf_agg ON true
LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cf.id,
        'customfield_id', cf.customfield_id,
        'field_name', cf.field_name,
        'field_label', cf.field_label,
        'field_type', cf.field_type,
        'required', cf.required,
        'value', cf.value,
        'value_json', cf.value_json,
        'value_date', cf.value_date,
        'value_time', cf.value_time,
        'editor', cf.editor,
        'selected_options', cf.selected_options,
        'searchable_value', cf.searchable_value
    )) AS custom_fields
    FROM public.mv_company_contact_custom_fields cf
    WHERE cf.contact_id = c.id
        AND cf.tenant_id = c.tenant_id
        AND cf.workspace_id = c.workspace_id
) cc_agg ON true

WHERE c.status NOT IN ('deleted', 'draft')

GROUP BY 
    c.id, c.contact_id, c.name, c.email, c.tax_number, c.status,
    c.created_at, c.updated_at, c.created_by, c.updated_by,
    c.workspace_id, c.tenant_id, c.company_id,
    created_user.name, updated_user.name,
    c.opening_balance,
    c.credit,
    c.debit,   
    cf_agg.custom_fields,
    cc_agg.custom_fields;


-- ==========================================================================
-- MODULE: ASSET
-- ==========================================================================

-- ---- Job/Asset/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_asset_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM job_schema.asset_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT DISTINCT ON (ccfv.entity_id, ccfv.customfield_id)
    ccfv.entity_id as asset_id,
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
    
FROM job_schema.asset_customfield_value ccfv
INNER JOIN job_schema.asset_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN job_schema.assets c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active'
-- Keep only the latest value per entity and custom field
ORDER BY ccfv.entity_id, ccfv.customfield_id,
    ccfv.updated_at DESC NULLS LAST, ccfv.created_at DESC NULLS LAST, ccfv.id;


CREATE INDEX idx_mv_asset_cf_asset_id
ON public.mv_asset_custom_fields(asset_id);

CREATE INDEX idx_mv_asset_cf_customfield_id
ON public.mv_asset_custom_fields(customfield_id);

CREATE INDEX idx_mv_asset_cf_tenant_workspace
ON public.mv_asset_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_asset_cf_field_name
ON public.mv_asset_custom_fields(field_name);

CREATE INDEX idx_mv_asset_cf_field_type
ON public.mv_asset_custom_fields(field_type);

CREATE INDEX idx_mv_asset_cf_value
ON public.mv_asset_custom_fields(value);

CREATE INDEX idx_mv_asset_cf_value_date
ON public.mv_asset_custom_fields(value_date);

CREATE INDEX idx_mv_asset_cf_searchable_gin
ON public.mv_asset_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_asset_cf_selected_options_gin
ON public.mv_asset_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_asset_cf_asset_field
ON public.mv_asset_custom_fields(asset_id, field_name);

CREATE INDEX idx_mv_asset_cf_workspace_field_value
ON public.mv_asset_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_asset_cf_unique
ON public.mv_asset_custom_fields(asset_id, customfield_id);

-- ---- Job/Asset/asset.sql ----
CREATE MATERIALIZED VIEW public.mv_assets AS
SELECT 
    a.id,
    a.location_id,
    loc.name AS primary_location_name,
    a.name,
    a.customer_type,
    a.company_id,
    comp.name AS company_name,
    a.contact_id,
    cont.name AS contact_name,
    a.status,
    a.prefix,
    a.number,
    a.asset_location,
    a.description,
    a.warranty_reminder_enabled,
    a.serial_no,
    a.model_no,
    a.manufacturer,
    a.year,
    a.asset_type_id,
    at.option AS asset_type_name,
    a.installation_date,
    a.warranty_expiry_date,
    a.criticality_id,
    cr.option AS criticality_name,
    a.created_at,
    a.updated_at,
    a.created_by,
    a.updated_by,
    a.workspace_id,
    a.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,
    -- Custom Fields from lateral join
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields
FROM job_schema.assets a
LEFT JOIN user_schema.companies comp ON a.company_id = comp.id::text
LEFT JOIN user_schema.contacts cont ON a.contact_id = cont.id::text
LEFT JOIN user_schema.locations loc ON a.location_id = loc.id::text
LEFT JOIN job_schema.asset_defaultfield_option cr ON cr.id = a.criticality_id AND cr.status = 'active'
LEFT JOIN job_schema.asset_defaultfield_option at ON at.id = a.asset_type_id AND at.status = 'active'
LEFT JOIN user_schema.users created_user ON a.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON a.updated_by = updated_user.id
LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cf.id,
        'customfield_id', cf.customfield_id,
        'field_name', cf.field_name,
        'field_label', cf.field_label,
        'field_type', cf.field_type,
        'required', cf.required,
        'value', cf.value,
        'value_json', cf.value_json,
        'value_date', cf.value_date,
        'value_time', cf.value_time,
        'editor', cf.editor,
        'selected_options', cf.selected_options,
        'searchable_value', cf.searchable_value
    )) AS custom_fields
    FROM public.mv_asset_custom_fields cf
    WHERE cf.asset_id = a.id
        AND cf.tenant_id = a.tenant_id
        AND cf.workspace_id = a.workspace_id
) cf_agg ON true
WHERE a.status NOT IN ('deleted', 'draft')
GROUP BY 
    a.id, a.location_id,loc.name, a.name,a.status, a.customer_type, a.company_id, comp.name, a.contact_id, cont.name,
    a.prefix, a.number, a.asset_location, a.description, a.serial_no, a.warranty_reminder_enabled,
    a.model_no, a.manufacturer, a.year, a.asset_type_id, at.option,
    a.installation_date, a.warranty_expiry_date, a.criticality_id, cr.option,
    a.created_at, a.updated_at, a.created_by, a.updated_by,
    a.workspace_id, a.tenant_id, created_user.name, updated_user.name,
    cf_agg.custom_fields;

-- Recommended: Add a unique index to allow concurrent refresh
CREATE UNIQUE INDEX idx_mv_assets_id ON public.mv_assets (id);


-- ==========================================================================
-- MODULE: AMC
-- ==========================================================================

-- ---- Job/Amc/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_amc_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM job_schema.amc_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT DISTINCT ON (ccfv.entity_id, ccfv.customfield_id)
    ccfv.entity_id as amc_id,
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
    
FROM job_schema.amc_customfield_value ccfv
INNER JOIN job_schema.amc_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN job_schema.amcs c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active'
-- Keep only the latest value per entity and custom field
ORDER BY ccfv.entity_id, ccfv.customfield_id,
    ccfv.updated_at DESC NULLS LAST, ccfv.created_at DESC NULLS LAST, ccfv.id;


CREATE INDEX idx_mv_amc_cf_amc_id
ON public.mv_amc_custom_fields(amc_id);

CREATE INDEX idx_mv_amc_cf_customfield_id
ON public.mv_amc_custom_fields(customfield_id);

CREATE INDEX idx_mv_amc_cf_tenant_workspace
ON public.mv_amc_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_amc_cf_field_name
ON public.mv_amc_custom_fields(field_name);

CREATE INDEX idx_mv_amc_cf_field_type
ON public.mv_amc_custom_fields(field_type);

CREATE INDEX idx_mv_amc_cf_value
ON public.mv_amc_custom_fields(value);

CREATE INDEX idx_mv_amc_cf_value_date
ON public.mv_amc_custom_fields(value_date);

CREATE INDEX idx_mv_amc_cf_searchable_gin
ON public.mv_amc_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_amc_cf_selected_options_gin
ON public.mv_amc_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_amc_cf_amc_field
ON public.mv_amc_custom_fields(amc_id, field_name);

CREATE INDEX idx_mv_amc_cf_workspace_field_value
ON public.mv_amc_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_amc_cf_unique
ON public.mv_amc_custom_fields(amc_id, customfield_id);

-- ---- Job/Amc/amc_assets.sql ----
CREATE MATERIALIZED VIEW public.mv_amc_assets_agg AS
SELECT 
    ja.amc_id,
    COUNT(DISTINCT a.id) as amc_asset_count,
    string_agg(DISTINCT a.name, ', ' ORDER BY a.name) as amc_asset_names,
    array_agg(a.id::text ) AS amc_asset_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', a.id,
            'name', a.name
        )
    ) as amc_assets
FROM job_schema.amc_types ja
INNER JOIN job_schema.assets a
    ON ja.asset_id = a.id
WHERE ja.status = 'active' AND ja.type = 'asset'
  AND a.status = 'active'
GROUP BY ja.amc_id;

-- ---- Job/Amc/amc_services.sql ----
CREATE MATERIALIZED VIEW public.mv_amc_services_agg AS
SELECT 
    ja.amc_id,
    COUNT(DISTINCT i.id) as amc_service_count,
    string_agg(DISTINCT i.item_name, ', ' ORDER BY i.item_name) as amc_service_names,
    array_agg(i.id::text ) AS amc_service_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', i.id,
            'name', i.item_name
        )
    ) as amc_services
FROM job_schema.amc_types ja
INNER JOIN accounting_schema.inventory_items i
    ON ja.service_id = i.id
WHERE ja.status = 'active' AND ja.type = 'service'
GROUP BY ja.amc_id;

-- ---- Job/Amc/amc.sql ----
CREATE MATERIALIZED VIEW public.mv_amcs AS
SELECT 
    a.id,
    a.location_id,
    loc.name AS primary_location_name,

    a.title,
    a.customer_type,
    a.company_id,
    comp.name AS company_name,
    a.contact_id,
    cont.name AS contact_name,
    a.status,

    a.prefix,
    a.number,
    a.amc_location,

    a.description,

    a.amc_type,
    a.value,
    a.no_of_visit,
    a.contract,
    a.reminder,
    a.start_date,
    a.expiry_date,

    a.created_at,
    a.updated_at,
    a.created_by,
    a.updated_by,
    a.workspace_id,
    a.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,
    -- Custom Fields from lateral join
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields,

    amc_servies.amc_service_names,
    amc_servies.amc_service_ids,
    amc_servies.amc_services,
    
    amc_assets.amc_asset_names,
    amc_assets.amc_asset_ids,
    amc_assets.amc_assets

FROM job_schema.amcs a
LEFT JOIN user_schema.companies comp ON a.company_id = comp.id::text
LEFT JOIN user_schema.contacts cont ON a.contact_id = cont.id::text
LEFT JOIN user_schema.locations loc ON a.location_id = loc.id::text
LEFT JOIN user_schema.users created_user ON a.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON a.updated_by = updated_user.id

LEFT JOIN public.mv_amc_services_agg amc_servies ON amc_servies.amc_id = a.id
LEFT JOIN public.mv_amc_assets_agg amc_assets ON amc_assets.amc_id = a.id


LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cf.id,
        'customfield_id', cf.customfield_id,
        'field_name', cf.field_name,
        'field_label', cf.field_label,
        'field_type', cf.field_type,
        'required', cf.required,
        'value', cf.value,
        'value_json', cf.value_json,
        'value_date', cf.value_date,
        'value_time', cf.value_time,
        'editor', cf.editor,
        'selected_options', cf.selected_options,
        'searchable_value', cf.searchable_value
    )) AS custom_fields
    FROM public.mv_amc_custom_fields cf
    WHERE cf.amc_id = a.id
        AND cf.tenant_id = a.tenant_id
        AND cf.workspace_id = a.workspace_id
) cf_agg ON true
WHERE a.status NOT IN ('deleted', 'draft')
GROUP BY 
    a.id, a.location_id,loc.name, a.title, a.status, a.customer_type, a.company_id, comp.name, a.contact_id, cont.name,
    a.prefix, a.number, a.amc_location, a.description, a.amc_type, a.value,  a.no_of_visit, a.contract, a.reminder, a.start_date, a.expiry_date,
    a.created_at, a.updated_at, a.created_by, a.updated_by,
    a.workspace_id, a.tenant_id, created_user.name, updated_user.name,
    cf_agg.custom_fields,
    amc_servies.amc_service_names,
    amc_servies.amc_service_ids,
    amc_servies.amc_services,
    amc_assets.amc_asset_names,
    amc_assets.amc_asset_ids,
    amc_assets.amc_assets;

-- Recommended: Add a unique index to allow concurrent refresh
CREATE UNIQUE INDEX idx_mv_amcs_id ON public.mv_amcs (id);


-- ==========================================================================
-- MODULE: JOB  (also required by LEAD: mv_job_custom_fields, and TASK: mv_job_technicians_agg)
-- ==========================================================================

-- ---- Job/Job/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_job_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM job_schema.job_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT DISTINCT ON (ccfv.entity_id, ccfv.customfield_id)
    ccfv.entity_id as job_id,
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
    
FROM job_schema.job_customfield_value ccfv
INNER JOIN job_schema.job_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN job_schema.jobs c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active'
-- Keep only the latest value per entity and custom field
ORDER BY ccfv.entity_id, ccfv.customfield_id,
    ccfv.updated_at DESC NULLS LAST, ccfv.created_at DESC NULLS LAST, ccfv.id;


CREATE INDEX idx_mv_job_cf_job_id
ON public.mv_job_custom_fields(job_id);

CREATE INDEX idx_mv_job_cf_customfield_id
ON public.mv_job_custom_fields(customfield_id);

CREATE INDEX idx_mv_job_cf_tenant_workspace
ON public.mv_job_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_job_cf_field_name
ON public.mv_job_custom_fields(field_name);

CREATE INDEX idx_mv_job_cf_field_type
ON public.mv_job_custom_fields(field_type);

CREATE INDEX idx_mv_job_cf_value
ON public.mv_job_custom_fields(value);

CREATE INDEX idx_mv_job_cf_value_date
ON public.mv_job_custom_fields(value_date);

CREATE INDEX idx_mv_job_cf_searchable_gin
ON public.mv_job_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_job_cf_selected_options_gin
ON public.mv_job_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_job_cf_job_field
ON public.mv_job_custom_fields(job_id, field_name);

CREATE INDEX idx_mv_job_cf_workspace_field_value
ON public.mv_job_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_job_cf_unique
ON public.mv_job_custom_fields(job_id, customfield_id);

-- ---- Job/Job/add_on_custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_job_add_on_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM job_schema.job_add_on_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT DISTINCT ON (ccfv.entity_id, ccfv.customfield_id)
    ccfv.entity_id as job_id,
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
    
FROM job_schema.job_add_on_customfield_value ccfv
INNER JOIN job_schema.job_add_on_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN job_schema.jobs c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active'
-- Keep only the latest value per entity and custom field
ORDER BY ccfv.entity_id, ccfv.customfield_id,
    ccfv.updated_at DESC NULLS LAST, ccfv.created_at DESC NULLS LAST, ccfv.id;



CREATE INDEX idx_mv_job_cf_add_on_job_id
ON public.mv_job_add_on_custom_fields(job_id);

CREATE INDEX idx_mv_job_cf_add_on_customfield_id
ON public.mv_job_add_on_custom_fields(customfield_id);

CREATE INDEX idx_mv_job_cf_add_on_tenant_workspace
ON public.mv_job_add_on_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_job_cf_add_on_field_name
ON public.mv_job_add_on_custom_fields(field_name);

CREATE INDEX idx_mv_job_cf_add_on_field_type
ON public.mv_job_add_on_custom_fields(field_type);

CREATE INDEX idx_mv_job_cf_add_on_value
ON public.mv_job_add_on_custom_fields(value);

CREATE INDEX idx_mv_job_cf_add_on_value_date
ON public.mv_job_add_on_custom_fields(value_date);

CREATE INDEX idx_mv_job_cf_add_on_searchable_gin
ON public.mv_job_add_on_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_job_cf_add_on_selected_options_gin
ON public.mv_job_add_on_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_job_cf_add_on_job_field
ON public.mv_job_add_on_custom_fields(job_id, field_name);

CREATE INDEX idx_mv_job_cf_add_on_workspace_field_value
ON public.mv_job_add_on_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_job_cf_add_on_unique
ON public.mv_job_add_on_custom_fields(job_id, customfield_id);

-- ---- Job/Job/amc_assets.sql ----
CREATE MATERIALIZED VIEW public.mv_job_amc_assets_agg AS
SELECT 
    ja.job_id,
    COUNT(DISTINCT a.id) as amc_asset_count,
    string_agg(DISTINCT a.name, ', ' ORDER BY a.name) as amc_asset_names,
    array_agg(a.id::text ) AS amc_asset_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', a.id,
            'name', a.name
        )
    ) as job_amc_assets
FROM job_schema.job_amc_or_assets ja
INNER JOIN job_schema.assets a
    ON ja.asset_id = a.id
WHERE ja.status = 'active' AND ja.service_category = 'Amc' AND ja.amc_type = 'Asset'
  AND a.status = 'active'
GROUP BY ja.job_id;

-- ---- Job/Job/amc_services.sql ----
CREATE MATERIALIZED VIEW public.mv_job_amc_services_agg AS
SELECT 
    ja.job_id,
    COUNT(DISTINCT i.id) as amc_service_count,
    string_agg(DISTINCT i.item_name, ', ' ORDER BY i.item_name) as amc_service_names,
    array_agg(i.id::text ) AS amc_service_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', i.id,
            'name', i.item_name
        )
    ) as job_amc_services
FROM job_schema.job_amc_or_assets ja
INNER JOIN accounting_schema.inventory_items i
    ON ja.service_id = i.id::text
WHERE ja.status = 'active' AND ja.service_category = 'Amc' AND ja.amc_type = 'Service'
  AND i.status = 'active' AND i.item_type = 'Service'
GROUP BY ja.job_id;

-- ---- Job/Job/assets.sql ----
CREATE MATERIALIZED VIEW public.mv_job_assets_agg AS
SELECT 
    ja.job_id,
    COUNT(DISTINCT a.id) as asset_count,
    string_agg(DISTINCT a.name, ', ' ORDER BY a.name) as asset_names,
    string_agg(DISTINCT a.serial_no, ', ' ORDER BY a.serial_no) FILTER (WHERE a.serial_no IS NOT NULL AND a.serial_no <> '') as serial_numbers,
    string_agg(DISTINCT a.model_no, ', ' ORDER BY a.model_no) FILTER (WHERE a.model_no IS NOT NULL AND a.model_no <> '') as model_numbers,
    array_agg(a.id::text ) AS asset_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', a.id,
            'name', a.name
        )
    ) as job_assets
FROM job_schema.job_amc_or_assets ja
INNER JOIN job_schema.assets a
    ON ja.asset_id = a.id
INNER JOIN job_schema.jobs j
    ON j.id = ja.job_id
-- Same rule as the job list: an Asset job uses its Asset rows, an AMC job uses
-- its AMC asset rows (amc_type = 'Asset').
WHERE ja.status = 'active'
  AND a.status = 'active'
  AND (
        (j.service_category = 'Asset' AND ja.service_category = 'Asset')
     OR (j.service_category = 'Amc' AND ja.service_category = 'Amc' AND ja.amc_type = 'Asset')
  )
GROUP BY ja.job_id;

-- ---- Job/Job/checklist.sql ----
CREATE MATERIALIZED VIEW public.mv_job_checklists_agg AS
SELECT 
    ac.job_id,

    COUNT(*) AS checklist_count,

    string_agg(
        cs.name,
        ', '
        ORDER BY cs.name
    ) AS checklist_names,

	array_agg(
	    cs.id::text
	) AS checklist_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', cs.id,
            'name', cs.name,
            'description', cs.description,
            'for_job', cs.for_job
        )
        ORDER BY cs.name
    ) AS assign_checklists

FROM job_schema.assign_checklists ac

JOIN job_schema.checklist_settings cs
  ON cs.id = ac.checklist_settings_id

WHERE
    -- ✅ job only
    ac.job_id IS NOT NULL
    -- ✅ active records
    AND ac.status = 'active'
    AND cs.status = 'active'

GROUP BY ac.job_id;

-- ---- Job/Job/cost_tracking.sql ----
CREATE MATERIALIZED VIEW public.mv_job_cost_tracking_agg AS
SELECT 
    jac.job_id,
    jsonb_agg(
        jsonb_build_object(
            'id', jac.id,
            'cost', jac.cost
        )
    ) as job_add_costs
FROM job_schema.job_add_costs jac
LEFT JOIN job_schema.job_cost_tracking_settings cts 
    ON jac.cost_tracking_category_id = cts.id 
    AND cts.status = 'active'
WHERE jac.status = 'active'
GROUP BY jac.job_id;

-- ---- Job/Job/teams.sql ----
CREATE MATERIALIZED  VIEW public.mv_job_teams_agg AS
SELECT 
    jat.job_id,
    string_agg(t.name, ', ' ORDER BY t.name) as team_names,
    array_agg(t.id::text) AS assigned_teams_ids,
    jsonb_agg(
        jsonb_build_object(
            'team_id', t.id,
            'team_name', t.name
        ) ORDER BY jat.created_at, jat.id
    ) as assigned_teams
FROM job_schema.job_assigned_teams jat
INNER JOIN user_schema.teams t ON jat.team_id = t.id
WHERE jat.status = 'active'
GROUP BY jat.job_id;

-- ---- Job/Job/technicians.sql ----
CREATE MATERIALIZED VIEW public.mv_job_technicians_agg AS
SELECT 
    jat.job_id,
	string_agg(u.name, ', ' ORDER BY u.name) as technician_names,
    MIN((jat.reached_date + COALESCE(jat.reached_time, TIME '00:00')) AT TIME ZONE 'UTC') FILTER (WHERE jat.reached_date IS NOT NULL) as technician_reached_at,
    MAX((jat.completed_date + COALESCE(jat.completed_time, TIME '00:00')) AT TIME ZONE 'UTC') FILTER (WHERE jat.completed_date IS NOT NULL) as technician_completed_at,
    array_agg(u.id::text ) AS assigned_technicians_ids,
    jsonb_agg(
        jsonb_build_object(
            'user_id', u.id,
            'name', u.name
        ) ORDER BY jat.created_at, jat.id
    ) as assigned_technicians
FROM job_schema.job_assigned_technicians jat
INNER JOIN user_schema.users u ON jat.user_id = u.id
WHERE jat.status = 'active'
GROUP BY jat.job_id;

-- ---- Job/Job/time_tracking.sql ----
CREATE MATERIALIZED VIEW public.mv_job_time_tracking_agg AS
SELECT 
    jat.job_id,
    jsonb_agg(
        DISTINCT jsonb_build_object(
            'hours', jat.hours,
            'minutes', jat.minutes
        )
    ) as job_add_times
    
FROM job_schema.job_add_times jat
LEFT JOIN job_schema.job_time_tracking_settings tts 
    ON jat.time_tracking_service_id = tts.id 
    AND tts.status = 'active'
WHERE jat.status = 'active'
GROUP BY jat.job_id;

-- ---- Job/Job/job.sql ----
CREATE MATERIALIZED VIEW public.mv_jobs AS
SELECT 
    /* CORE JOB IDENTIFIERS */
    j.id,
    j.encrypted_id,
    j.job_no,
    j.serial_job_no,
    j.is_revisit,
    j.parent_job_id,

    /* CUSTOMER INFORMATION */
    j.customer_type,
    j.company_id,
    comp.name AS company_name,
    j.contact_id,
    cont.name AS contact_name,
    j.lead_id,
    l.name AS lead_name,

    /* JOB BASIC INFO */
    j.title,
    j.description,
    j.job_type,
    j.job_status,
    j.service_category,
    j.location,
    j.estimated_hours,
    j.estimated_minutes,
    j.location_id,
    loc.name AS primary_location_name,
    
    /* SCHEDULING */
    j.job_created_from,
    j.job_start_date,
    j.job_start_time,
    j.job_end_date,
    j.job_end_time,
    j.assign_to,

    /* TIME TRACKING */
    j.actual_time_spent,
    j.job_value,
    COALESCE(j.actual_start_at, techs.technician_reached_at) AS actual_start_at,
    COALESCE(j.actual_completed_at, j.completed_at AT TIME ZONE 'UTC', techs.technician_completed_at) AS actual_completed_at,
    COALESCE(revisits.revisit_count, 0)::int AS revisit_count,
    COALESCE(assets.asset_count, 0)::int AS asset_count,
    assets.serial_numbers,
    assets.model_numbers,
    j.tenant_id,
    j.workspace_id,
    j.created_by,
    j.updated_by,
    j.updated_at,
    j.created_at,
    j.status,

    /* JOB CLASSIFICATIONS */
    j.business_unit_id,
    bu.option AS business_unit_name,
    j.service_type_id,
    st.option AS service_type_name,
    j.priority_id,
    pr.option AS priority_name,
    
    /* AMC INFORMATION */
    j.amc_id,
    amc.title AS amc_title,

    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    techs.technician_names,
    techs.assigned_technicians_ids,
    techs.assigned_technicians,
    
    time_track.job_add_times,
    cost_track.job_add_costs,
    
    teams.team_names,
    teams.assigned_teams_ids,
    teams.assigned_teams,

    checklists.checklist_names,
    checklists.checklist_ids,
    checklists.assign_checklists,
    
    amc_assets.amc_asset_names,
    amc_assets.amc_asset_ids,
    amc_assets.job_amc_assets,
    
    amc_servies.amc_service_names,
    amc_servies.amc_service_ids,
    amc_servies.job_amc_services,
    
    assets.asset_names,
    assets.asset_ids,
    assets.job_assets,

    COALESCE(
        array_agg(DISTINCT jt.tag ORDER BY jt.tag)
        FILTER (WHERE jt.tag IS NOT NULL),
        ARRAY[]::text[]
    ) AS tags,

    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields,
    COALESCE(cf_add_on_agg.add_on_custom_fields, '[]'::jsonb) AS add_on_custom_fields

FROM job_schema.jobs j
LEFT JOIN job_schema.job_defaultfield_option bu ON bu.id = j.business_unit_id AND bu.status = 'active'
LEFT JOIN job_schema.job_defaultfield_option st ON st.id = j.service_type_id AND st.status = 'active'
LEFT JOIN job_schema.job_defaultfield_option pr ON pr.id = j.priority_id AND pr.status = 'active'
LEFT JOIN user_schema.companies comp ON j.company_id = comp.id::text
LEFT JOIN user_schema.contacts cont ON j.contact_id = cont.id::text
LEFT JOIN user_schema.locations loc ON j.location_id = loc.id::text
LEFT JOIN job_schema.leads l ON j.lead_id = l.id AND l.status = 'active'
LEFT JOIN job_schema.amcs amc ON j.amc_id = amc.id AND amc.status = 'active'
LEFT JOIN user_schema.users created_user ON j.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON j.updated_by = updated_user.id
LEFT JOIN job_schema.job_tags jt ON jt.job_id = j.id AND jt.status = 'active'
LEFT JOIN public.mv_job_technicians_agg techs ON techs.job_id = j.id
LEFT JOIN public.mv_job_teams_agg teams ON teams.job_id = j.id
LEFT JOIN public.mv_job_checklists_agg checklists ON checklists.job_id = j.id
LEFT JOIN public.mv_job_time_tracking_agg time_track ON time_track.job_id = j.id
LEFT JOIN public.mv_job_cost_tracking_agg cost_track ON cost_track.job_id = j.id
LEFT JOIN public.mv_job_assets_agg assets ON assets.job_id = j.id
LEFT JOIN public.mv_job_amc_services_agg amc_servies ON amc_servies.job_id = j.id
LEFT JOIN public.mv_job_amc_assets_agg amc_assets ON amc_assets.job_id = j.id
LEFT JOIN (
    SELECT job_id, COUNT(*) AS revisit_count
    FROM job_schema.job_revisits
    WHERE status = 'active'
    GROUP BY job_id
) revisits ON revisits.job_id = j.id

LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cf.id,
        'customfield_id', cf.customfield_id,
        'field_name', cf.field_name,
        'field_label', cf.field_label,
        'field_type', cf.field_type,
        'required', cf.required,
        'value', cf.value,
        'value_json', cf.value_json,
        'value_date', cf.value_date,
        'value_time', cf.value_time,
        'editor', cf.editor,
        'selected_options', cf.selected_options,
        'searchable_value', cf.searchable_value
    )) AS custom_fields
    FROM public.mv_job_custom_fields cf
    WHERE cf.job_id = j.id
) cf_agg ON true

LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cfaddon.id,
        'customfield_id', cfaddon.customfield_id,
        'field_name', cfaddon.field_name,
        'field_label', cfaddon.field_label,
        'field_type', cfaddon.field_type,
        'required', cfaddon.required,
        'value', cfaddon.value,
        'value_json', cfaddon.value_json,
        'value_date', cfaddon.value_date,
        'value_time', cfaddon.value_time,
        'editor', cfaddon.editor,
        'selected_options', cfaddon.selected_options,
        'searchable_value', cfaddon.searchable_value
    )) AS add_on_custom_fields
    FROM public.mv_job_add_on_custom_fields cfaddon
    WHERE cfaddon.job_id = j.id
) cf_add_on_agg ON true

WHERE j.status NOT IN ('deleted', 'draft') AND j.job_type = 'Job'
GROUP BY
    j.id, j.encrypted_id, j.job_no, j.serial_job_no, j.is_revisit, j.parent_job_id,
    j.actual_start_at, j.actual_completed_at, j.completed_at, techs.technician_reached_at,
    techs.technician_completed_at, assets.asset_count, revisits.revisit_count,
    assets.serial_numbers, assets.model_numbers, j.customer_type, j.company_id, comp.name, j.contact_id, 
    cont.name, j.lead_id, l.name, j.title, j.description, j.job_type, j.job_status, 
    j.service_category, j.location, j.location_id, loc.name, j.estimated_hours, 
    j.estimated_minutes, j.job_created_from, j.job_start_date, j.job_start_time, 
    j.job_end_date, j.job_end_time, j.actual_time_spent, j.job_value, j.tenant_id, 
    j.workspace_id, j.created_by, j.updated_by, j.updated_at, j.created_at, j.status, 
    j.business_unit_id, bu.option, j.service_type_id, st.option, j.priority_id, pr.option, 
    j.amc_id, amc.title, created_user.name, updated_user.name, techs.technician_names, 
    j.assign_to, techs.assigned_technicians_ids, techs.assigned_technicians, time_track.job_add_times, 
    cost_track.job_add_costs, teams.team_names, teams.assigned_teams_ids, teams.assigned_teams, 
    checklists.checklist_names, checklists.checklist_ids, checklists.assign_checklists, 
    amc_assets.amc_asset_names, amc_assets.amc_asset_ids, amc_assets.job_amc_assets, 
    amc_servies.amc_service_names, amc_servies.amc_service_ids, amc_servies.job_amc_services, 
    assets.asset_names, assets.asset_ids, assets.job_assets, cf_agg.custom_fields, 
    cf_add_on_agg.add_on_custom_fields;

CREATE UNIQUE INDEX idx_mv_jobs_pk
ON public.mv_jobs(id);

CREATE INDEX idx_mv_jobs_tenant_workspace
ON public.mv_jobs(tenant_id, workspace_id);

CREATE INDEX idx_mv_jobs_job_no
ON public.mv_jobs(job_no);

CREATE INDEX idx_mv_jobs_encrypted_id
ON public.mv_jobs(encrypted_id);

CREATE INDEX idx_mv_jobs_company
ON public.mv_jobs(company_id);

CREATE INDEX idx_mv_jobs_contact
ON public.mv_jobs(contact_id);

CREATE INDEX idx_mv_jobs_lead
ON public.mv_jobs(lead_id);

CREATE INDEX idx_mv_jobs_job_status
ON public.mv_jobs(job_status);

CREATE INDEX idx_mv_jobs_job_type
ON public.mv_jobs(job_type);

CREATE INDEX idx_mv_jobs_service_category
ON public.mv_jobs(service_category);

CREATE INDEX idx_mv_jobs_priority
ON public.mv_jobs(priority_id);

CREATE INDEX idx_mv_jobs_business_unit
ON public.mv_jobs(business_unit_id);

CREATE INDEX idx_mv_jobs_service_type
ON public.mv_jobs(service_type_id);

CREATE INDEX idx_mv_jobs_start_date
ON public.mv_jobs(job_start_date);

CREATE INDEX idx_mv_jobs_end_date
ON public.mv_jobs(job_end_date);

CREATE INDEX idx_mv_jobs_created_at
ON public.mv_jobs(created_at);

CREATE INDEX idx_mv_jobs_updated_at
ON public.mv_jobs(updated_at);

CREATE INDEX idx_mv_jobs_amc
ON public.mv_jobs(amc_id);

CREATE INDEX idx_mv_jobs_technicians_gin
ON public.mv_jobs
USING gin (assigned_technicians_ids);

CREATE INDEX idx_mv_jobs_teams_gin
ON public.mv_jobs
USING gin (assigned_teams_ids);

CREATE INDEX idx_mv_jobs_tags_gin
ON public.mv_jobs
USING gin (tags);


-- ==========================================================================
-- MODULE: LEAD  (needs JOB section first)

-- ==========================================================================

-- ---- Job/Lead/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_lead_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM job_schema.lead_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT DISTINCT ON (ccfv.entity_id, ccfv.customfield_id)
    ccfv.entity_id as lead_id,
    c.workspace_id,
    c.tenant_id,
    ccf.id as customfield_id,
    ccf.label as field_name,
    ccf.field_type,
    ccf.label as field_label,
    ccf.required,
    ccfv.editor,
    
    -- All value types (only one will be populated based on field_type)
    ccfv.id,
    ccfv.value,
    ccfv.value_json,
    ccfv.value_date,
    ccfv.value_time,
    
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
    
FROM job_schema.lead_customfield_value ccfv
INNER JOIN job_schema.lead_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN job_schema.leads c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active'
-- Keep only the latest value per entity and custom field
ORDER BY ccfv.entity_id, ccfv.customfield_id,
    ccfv.updated_at DESC NULLS LAST, ccfv.created_at DESC NULLS LAST, ccfv.id;


CREATE INDEX idx_mv_lead_cf_lead_id
ON public.mv_lead_custom_fields(lead_id);

CREATE INDEX idx_mv_lead_cf_customfield_id
ON public.mv_lead_custom_fields(customfield_id);

CREATE INDEX idx_mv_lead_cf_tenant_workspace
ON public.mv_lead_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_lead_cf_field_name
ON public.mv_lead_custom_fields(field_name);

CREATE INDEX idx_mv_lead_cf_field_type
ON public.mv_lead_custom_fields(field_type);

CREATE INDEX idx_mv_lead_cf_value
ON public.mv_lead_custom_fields(value);

CREATE INDEX idx_mv_lead_cf_value_date
ON public.mv_lead_custom_fields(value_date);

CREATE INDEX idx_mv_lead_cf_searchable_gin
ON public.mv_lead_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_lead_cf_selected_options_gin
ON public.mv_lead_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_lead_cf_lead_field
ON public.mv_lead_custom_fields(lead_id, field_name);

CREATE INDEX idx_mv_lead_cf_workspace_field_value
ON public.mv_lead_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_lead_cf_unique
ON public.mv_lead_custom_fields(lead_id, customfield_id);

-- ---- Job/Lead/forms.sql ----
CREATE MATERIALIZED VIEW public.mv_lead_forms_agg AS
SELECT 
    ac.lead_id,

    COUNT(*) AS form_count,

    string_agg(
        cs.name,
        ', '
        ORDER BY cs.name
    ) AS form_names,

	array_agg(
	    cs.id::text
	) AS form_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', cs.id,
            'name', cs.name,
            'description', cs.description,
            'for_lead', cs.for_lead
        )
        ORDER BY cs.name
    ) AS assign_forms

FROM job_schema.assign_checklists ac

JOIN job_schema.checklist_settings cs
  ON cs.id = ac.checklist_settings_id

WHERE
    -- ✅ lead only
    ac.lead_id IS NOT NULL

    -- ✅ form meant for lead
    AND cs.for_lead = TRUE

    -- ✅ active records
    AND ac.status = 'active'
    AND cs.status = 'active'

GROUP BY ac.lead_id;

-- ---- Job/Lead/lead.sql ----
RESET ROLE;
-- reporting_user must read every MV built so far (incl. this module's forms/custom field MVs)
GRANT SELECT ON ALL TABLES IN SCHEMA public TO reporting_user;

SET ROLE reporting_user;
CREATE MATERIALIZED VIEW public.mv_leads AS
SELECT 
    /* CORE LEAD IDENTIFIERS */
    l.id,
    l.lead_no,

    /* CUSTOMER INFORMATION */
    l.customer_type,
    l.company_id,
    comp.name AS company_name,
    l.contact_id,
    cont.name AS contact_name,

    /* LEAD DETAILS */
    l.name,
    l.description,
    l.email,
    l.phone_number,
    l.country_code,
    l.lead_value,


    l.created_location,
    l.created_latitude,
    l.created_longitude,


    l.lead_location,
    l.lead_location_latitude,
    l.lead_location_longitude,


    l.is_converted_customer,
    l.status,
    l.last_comment,

    /* LOCATION */
    l.location_id,
    loc.name AS primary_location_name,

    /* PRIORITY */
    l.priority_id,
    pr.option AS priority_name,

    -- /* LEAD STATUS */
    l.lead_status_id,
    ls.option AS lead_status_name,
    ls.color_code AS lead_status_color,

    /* PIPELINE */
    l.pipeline_setting_id,
    pipeline.name AS pipeline_name,
    l.pipeline_stage_id,
    pipeline_stage.name AS pipeline_stage_name,

    /* FOLLOW UP */
    l.follow_up_date,
    l.follow_up_time,

    /* OWNERSHIP */
    l.lead_owner_id,
    lead_owner.name AS lead_owner_name,
    l.assign_to_id,
    assign_to.name AS assign_to_name,

    /* AUDIT */
    l.tenant_id,
    l.workspace_id,
    l.created_by,
    l.updated_by,
    l.created_at,
    l.updated_at,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    /* forms */
    forms.form_names,
    forms.form_ids,
    forms.assign_forms,

    /* TAGS */
    COALESCE(
        array_agg(DISTINCT jt.tag ORDER BY jt.tag)
        FILTER (WHERE jt.tag IS NOT NULL),
        ARRAY[]::text[]
    ) AS tags,

    /* ACTIVE FOLLOWUP DATES */
    COALESCE(fu_agg.active_followup_dates, ARRAY[]::date[]) AS active_followup_dates,

    /* CUSTOM FIELDS */
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM job_schema.leads l

/* LOOKUPS */
LEFT JOIN job_schema.lead_defaultfield_option pr
    ON pr.id = l.priority_id AND pr.status = 'active'

LEFT JOIN job_schema.lead_defaultfield_option ls
    ON ls.id = l.lead_status_id AND ls.status = 'active'

LEFT JOIN user_schema.companies comp
    ON l.company_id = comp.id::text

LEFT JOIN user_schema.contacts cont
    ON l.contact_id = cont.id::text

LEFT JOIN user_schema.locations loc
    ON l.location_id = loc.id::text

LEFT JOIN user_schema.users lead_owner
    ON l.lead_owner_id = lead_owner.id::text

LEFT JOIN user_schema.users assign_to
    ON l.assign_to_id = assign_to.id::text
	
LEFT JOIN user_schema.users created_user
    ON l.created_by = created_user.id

LEFT JOIN user_schema.users updated_user
    ON l.updated_by = updated_user.id

/* TAGS */
LEFT JOIN job_schema.lead_tags jt
    ON jt.lead_id = l.id

/* PIPELINE */
LEFT JOIN job_schema.lead_settings_pipelines pipeline
    ON pipeline.id = l.pipeline_setting_id

LEFT JOIN job_schema.lead_settings_pipeline_stages pipeline_stage
    ON pipeline_stage.id = l.pipeline_stage_id

/* forms */
LEFT JOIN public.mv_lead_forms_agg forms
    ON forms.lead_id = l.id

/* CUSTOM FIELDS (LATERAL) */
LEFT JOIN LATERAL (
    SELECT jsonb_agg(
        jsonb_build_object(
            'id', cf.id,
            'customfield_id', cf.customfield_id,
            'field_name', cf.field_name,
            'field_label', cf.field_label,
            'field_type', cf.field_type,
            'required', cf.required,
            'value', cf.value,
            'value_json', cf.value_json,
            'value_date', cf.value_date,
            'value_time', cf.value_time,
            'editor', cf.editor,
            'selected_options', cf.selected_options,
            'searchable_value', cf.searchable_value
        )
    ) AS custom_fields
    FROM public.mv_job_custom_fields cf
    WHERE cf.job_id = l.id
) cf_agg ON true

/* ACTIVE FOLLOWUP DATES (grouped once, not per row) */
LEFT JOIN (
    SELECT fu.lead_id, array_agg(
        fu.date
        ORDER BY
            CASE WHEN fu.date >= CURRENT_DATE THEN 0 ELSE 1 END,
            fu.date
    ) AS active_followup_dates
    FROM job_schema.followups fu
    WHERE fu.status = 'active'
      AND fu.is_followup_completed = false
      AND fu.date IS NOT NULL
    GROUP BY fu.lead_id
) fu_agg ON fu_agg.lead_id = l.id

WHERE l.status NOT IN ('deleted', 'draft')

GROUP BY
    l.id,
    l.lead_no,
    l.customer_type,
    l.company_id,
    comp.name,
    l.contact_id,
    cont.name,
    l.name,
    l.description,
    l.email,
    l.phone_number,
    l.country_code,
    l.lead_value,
    l.is_converted_customer,
    l.last_comment,
    l.status,
    l.location_id,
    loc.name,
    l.priority_id,
    pr.option,
    l.lead_status_id,
    ls.option,
    ls.color_code,
    l.pipeline_setting_id,
    pipeline.name,
    l.pipeline_stage_id,
    pipeline_stage.name,
    l.follow_up_date,
    l.follow_up_time,
    l.lead_owner_id,
	lead_owner.name,
    l.assign_to_id,
	assign_to.name,
    l.tenant_id,
    l.workspace_id,
    l.created_by,
    l.updated_by,
    l.created_at,
    l.updated_at,
    created_user.name,
    updated_user.name,
    forms.form_names,
    forms.form_ids,
    forms.assign_forms,
    cf_agg.custom_fields,
    fu_agg.active_followup_dates,

    l.created_location,
    l.created_latitude,
    l.created_longitude,


    l.lead_location,
    l.lead_location_latitude,
    l.lead_location_longitude;


CREATE UNIQUE INDEX idx_mv_leads_pk
ON public.mv_leads(id);

CREATE INDEX idx_mv_leads_tenant_workspace
ON public.mv_leads(tenant_id, workspace_id);

CREATE INDEX idx_mv_leads_lead_no
ON public.mv_leads(lead_no);

CREATE INDEX idx_mv_leads_company
ON public.mv_leads(company_id);

CREATE INDEX idx_mv_leads_contact
ON public.mv_leads(contact_id);

CREATE INDEX idx_mv_leads_status
ON public.mv_leads(status);

CREATE INDEX idx_mv_leads_priority
ON public.mv_leads(priority_id);

CREATE INDEX idx_mv_leads_created_at
ON public.mv_leads(created_at);

CREATE INDEX idx_mv_leads_updated_at
ON public.mv_leads(updated_at);

CREATE INDEX idx_mv_leads_tags_gin
ON public.mv_leads
USING gin (tags);



-- GRANT USAGE ON SCHEMA job_schema TO reporting_user;

-- GRANT SELECT ON job_schema.leads TO reporting_user;
-- RESET ROLE;
-- GRANT USAGE ON SCHEMA job_schema TO reporting_user;

-- GRANT SELECT ON job_schema.lead_defaultfield_option TO reporting_user;


RESET ROLE;

-- ==========================================================================
-- MODULE: TASK  (needs JOB section first)
-- ==========================================================================

-- ---- Job/Task/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_task_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM job_schema.task_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT DISTINCT ON (ccfv.entity_id, ccfv.customfield_id)
    ccfv.entity_id as task_id,
    c.workspace_id,
    c.tenant_id,
    ccf.id as customfield_id,
    ccf.label as field_name,
    ccf.field_type,
    ccf.label as field_label,
    ccf.required,
    ccfv.editor,
    -- All value types (only one will be populated based on field_type)
    ccfv.id,
    ccfv.value,
    ccfv.value_json,
    ccfv.value_date,
    ccfv.value_time,
    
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
    
FROM job_schema.task_customfield_value ccfv
INNER JOIN job_schema.task_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN job_schema.jobs c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active'
-- Keep only the latest value per entity and custom field
ORDER BY ccfv.entity_id, ccfv.customfield_id,
    ccfv.updated_at DESC NULLS LAST, ccfv.created_at DESC NULLS LAST, ccfv.id;


CREATE INDEX idx_mv_task_cf_task_id
ON public.mv_task_custom_fields(task_id);

CREATE INDEX idx_mv_task_cf_customfield_id
ON public.mv_task_custom_fields(customfield_id);

CREATE INDEX idx_mv_task_cf_tenant_workspace
ON public.mv_task_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_task_cf_field_name
ON public.mv_task_custom_fields(field_name);

CREATE INDEX idx_mv_task_cf_field_type
ON public.mv_task_custom_fields(field_type);

CREATE INDEX idx_mv_task_cf_value
ON public.mv_task_custom_fields(value);

CREATE INDEX idx_mv_task_cf_value_date
ON public.mv_task_custom_fields(value_date);

CREATE INDEX idx_mv_task_cf_searchable_gin
ON public.mv_task_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_task_cf_selected_options_gin
ON public.mv_task_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_task_cf_task_field
ON public.mv_task_custom_fields(task_id, field_name);

CREATE INDEX idx_mv_task_cf_workspace_field_value
ON public.mv_task_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_task_cf_unique
ON public.mv_task_custom_fields(task_id, customfield_id);

-- ---- Job/Task/forms.sql ----
CREATE MATERIALIZED VIEW public.mv_task_forms_agg AS
SELECT 
    ac.job_id as task_id,
 
    COUNT(*) AS form_count,

    string_agg(
        cs.name,
        ', '
        ORDER BY cs.name
    ) AS form_names,

	array_agg(
	    cs.id::text
	) AS form_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', cs.id,
            'name', cs.name,
            'description', cs.description,
            'for_task', cs.for_task
        )
        ORDER BY cs.name
    ) AS assign_forms

FROM job_schema.assign_checklists ac

JOIN job_schema.checklist_settings cs
  ON cs.id = ac.checklist_settings_id

WHERE
    -- ✅ task only
    ac.job_id IS NOT NULL

    -- ✅ checklist meant for task
    AND cs.for_task = TRUE

    -- ✅ active records
    AND ac.status = 'active'
    AND cs.status = 'active'

GROUP BY ac.job_id;

-- ---- Job/Task/task.sql ----
CREATE MATERIALIZED VIEW public.mv_tasks AS
SELECT 
    /* CORE JOB IDENTIFIERS */
    j.id,
    j.job_no as task_no,

    /* CUSTOMER INFORMATION */
    j.customer_type,
    j.company_id,
    comp.name AS company_name,
    j.contact_id,
    cont.name AS contact_name,
    j.lead_id,
    l.name AS lead_name,

    j.location_id,
    loc.name AS primary_location_name,
    j.location,

    j.title,
    j.description,
    j.job_start_date,
    j.job_start_time,
    j.job_end_date,
    j.job_end_time,

    /* JOB BASIC INFO */
    j.job_type,

    /* TIME TRACKING */
    j.tenant_id,
    j.workspace_id,
    j.created_by,
    j.updated_by,
    j.updated_at,
    j.created_at,
    j.status,

    /* JOB CLASSIFICATIONS */
    j.task_priority_id,
    pr.option AS priority_name,
        
    j.task_status_id,
    stat.option AS status_name,
    stat.slug AS status_slug,

	j.task_owner_id,
	task_owner.name as task_owner_name,
	
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    techs.technician_names,
    techs.assigned_technicians_ids,
    techs.assigned_technicians,
    
    forms.form_names,
    forms.form_ids,
    forms.assign_forms,
    
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM job_schema.jobs j
LEFT JOIN job_schema.task_defaultfield_option pr ON pr.id = j.priority_id AND pr.status = 'active'
LEFT JOIN job_schema.task_defaultfield_option stat ON stat.id = j.task_status_id AND stat.status = 'active'
LEFT JOIN user_schema.companies comp ON j.company_id = comp.id::text
LEFT JOIN user_schema.contacts cont ON j.contact_id = cont.id::text
LEFT JOIN user_schema.locations loc ON j.location_id = loc.id::text
LEFT JOIN job_schema.leads l ON j.lead_id = l.id AND l.status = 'active'
LEFT JOIN user_schema.users created_user ON j.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON j.updated_by = updated_user.id
LEFT JOIN user_schema.users task_owner ON j.task_owner_id = task_owner.id::text
LEFT JOIN public.mv_job_technicians_agg techs ON techs.job_id = j.id
LEFT JOIN public.mv_task_forms_agg forms ON forms.task_id = j.id

LEFT JOIN LATERAL (
    SELECT jsonb_agg(jsonb_build_object(
        'id', cf.id,
        'customfield_id', cf.customfield_id,
        'field_name', cf.field_name,
        'field_label', cf.field_label,
        'field_type', cf.field_type,
        'required', cf.required,
        'value', cf.value,
        'value_json', cf.value_json,
        'value_date', cf.value_date,
        'value_time', cf.value_time,
        'selected_options', cf.selected_options,
        'searchable_value', cf.searchable_value
    )) AS custom_fields
    FROM public.mv_task_custom_fields cf
    WHERE cf.task_id = j.id
) cf_agg ON true

WHERE j.status NOT IN ('DELETED', 'DRAFT')  AND j.job_type = 'Task'
GROUP BY
    j.id, j.job_no, j.customer_type, j.company_id, comp.name, j.contact_id, j.task_priority_id, j.task_status_id, stat.option, stat.slug,
    cont.name, j.lead_id, l.name, j.title, j.description, j.job_type, j.location, j.location_id, loc.name,  j.job_start_date, j.job_start_time, 
    j.job_end_date, j.job_end_time,  j.tenant_id, 
    j.workspace_id, j.created_by, j.updated_by, j.updated_at, j.created_at, j.status, 
     j.priority_id, pr.option, created_user.name, updated_user.name, techs.technician_names, 
    techs.assigned_technicians_ids, techs.assigned_technicians,
    forms.form_names, forms.form_ids, forms.assign_forms, task_owner.name, j.task_owner_id,
     cf_agg.custom_fields;


-- ==========================================================================
-- MODULE: DEAL

-- ==========================================================================

-- ---- Job/Deal/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_deal_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM job_schema.deal_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT DISTINCT ON (ccfv.entity_id, ccfv.customfield_id)
    ccfv.entity_id as deal_id,
    c.workspace_id,
    c.tenant_id,
    ccf.id as customfield_id,
    ccf.label as field_name,
    ccf.field_type,
    ccf.label as field_label,
    ccf.required,
    ccfv.editor,
    
    -- All value types (only one will be populated based on field_type)
    ccfv.id,
    ccfv.value,
    ccfv.value_json,
    ccfv.value_date,
    ccfv.value_time,
    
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
    
FROM job_schema.deal_customfield_value ccfv
INNER JOIN job_schema.deal_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN job_schema.deals c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active'
-- Keep only the latest value per entity and custom field
ORDER BY ccfv.entity_id, ccfv.customfield_id,
    ccfv.updated_at DESC NULLS LAST, ccfv.created_at DESC NULLS LAST, ccfv.id;


CREATE INDEX idx_mv_deal_cf_deal_id
ON public.mv_deal_custom_fields(deal_id);

CREATE INDEX idx_mv_deal_cf_customfield_id
ON public.mv_deal_custom_fields(customfield_id);

CREATE INDEX idx_mv_deal_cf_tenant_workspace
ON public.mv_deal_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_deal_cf_field_name
ON public.mv_deal_custom_fields(field_name);

CREATE INDEX idx_mv_deal_cf_field_type
ON public.mv_deal_custom_fields(field_type);

CREATE INDEX idx_mv_deal_cf_value
ON public.mv_deal_custom_fields(value);

CREATE INDEX idx_mv_deal_cf_value_date
ON public.mv_deal_custom_fields(value_date);

CREATE INDEX idx_mv_deal_cf_searchable_gin
ON public.mv_deal_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_deal_cf_selected_options_gin
ON public.mv_deal_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_deal_cf_deal_field
ON public.mv_deal_custom_fields(deal_id, field_name);

CREATE INDEX idx_mv_deal_cf_workspace_field_value
ON public.mv_deal_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_deal_cf_unique
ON public.mv_deal_custom_fields(deal_id, customfield_id);

-- ---- Job/Deal/forms.sql ----
CREATE MATERIALIZED VIEW public.mv_deal_forms_agg AS
SELECT 
    ac.deal_id,

    COUNT(*) AS form_count,

    string_agg(
        cs.name,
        ', '
        ORDER BY cs.name
    ) AS form_names,

	array_agg(
	    cs.id::text
	) AS form_ids,

    jsonb_agg(
        jsonb_build_object(
            'id', cs.id,
            'name', cs.name,
            'description', cs.description,
            'for_deal', cs.for_deal
        )
        ORDER BY cs.name
    ) AS assign_forms

FROM job_schema.assign_checklists ac

JOIN job_schema.checklist_settings cs
  ON cs.id = ac.checklist_settings_id

WHERE
    -- ✅ deal only
    ac.deal_id IS NOT NULL

    -- ✅ form meant for deal
    AND cs.for_deal = TRUE

    -- ✅ active records
    AND ac.status = 'active'
    AND cs.status = 'active'

GROUP BY ac.deal_id;

-- ---- Job/Deal/deal.sql ----
RESET ROLE;
-- reporting_user must read every MV built so far (incl. this module's forms/custom field MVs)
GRANT SELECT ON ALL TABLES IN SCHEMA public TO reporting_user;

SET ROLE reporting_user;
CREATE MATERIALIZED VIEW public.mv_deals AS
SELECT 
    /* CORE DEAL IDENTIFIERS */
    l.id,
    l.deal_no,
    l.prefix,
    l.prefix_number,
    l.number,
    l.reference,

    /* CUSTOMER INFORMATION */
    l.customer_type,
    l.company_id,
    comp.name AS company_name,
    l.contact_id,
    cont.name AS contact_name,

    /* DEAL DETAILS */
    l.name,
    l.description,
    l.email,
    l.phone_number,
    l.country_code,
    l.deal_value,


    l.created_location,
    l.created_latitude,
    l.created_longitude,


    l.deal_location,
    l.deal_location_latitude,
    l.deal_location_longitude,


    l.is_converted_customer,
    l.converted_customer_id,
    l.showing_phone_number,
    l.status,
    l.last_comment_id,
    l.last_comment,
    l.expected_closing_date,

    /* LOCATION */
    l.location_id,
    loc.name AS primary_location_name,

    /* PRIORITY */
    l.priority_id,
    pr.option AS priority_name,

    -- /* DEAL STATUS */
    l.deal_status_id,
    ls.option AS deal_status_name,
    ls.color_code AS deal_status_color,

    /* PIPELINE */
    l.pipeline_setting_id,
    pipeline.name AS pipeline_name,
    l.pipeline_stage_id,
    pipeline_stage.name AS pipeline_stage_name,
    pipeline_stage.color AS pipeline_stage_color,
    pipeline_stage.probability AS pipeline_stage_probability,
    pipeline_stage.is_terminal AS pipeline_stage_is_terminal,
    l.pipeline_order,

    /* FOLLOW UP */
    l.follow_up_date,
    l.follow_up_time,
    l.follow_up_reminder,
    l.follow_up_reminder_date,
    l.follow_up_reminder_text,
    l.follow_up_reminder_email,
    l.follow_up_reminder_whatsapp,

    /* OWNERSHIP */
    l.deal_owner_id,
    deal_owner.name AS deal_owner_name,
    l.assign_to_id,
    assign_to.name AS assign_to_name,

    /* AUDIT */
    l.tenant_id,
    l.workspace_id,
    l.created_by,
    l.updated_by,
    l.created_at,
    l.updated_at,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    /* forms */
    forms.form_names,
    forms.form_ids,
    forms.assign_forms,

    /* TAGS */
    COALESCE(
        array_agg(DISTINCT jt.tag ORDER BY jt.tag)
        FILTER (WHERE jt.tag IS NOT NULL),
        ARRAY[]::text[]
    ) AS tags,

    /* ACTIVE FOLLOWUP DATES */
    COALESCE(fu_agg.active_followup_dates, ARRAY[]::date[]) AS active_followup_dates,

    /* CUSTOM FIELDS */
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM job_schema.deals l

/* LOOKUPS */
LEFT JOIN job_schema.deal_defaultfield_option pr
    ON pr.id = l.priority_id AND pr.status = 'active'

LEFT JOIN job_schema.deal_defaultfield_option ls
    ON ls.id = l.deal_status_id AND ls.status = 'active'

LEFT JOIN user_schema.companies comp
    ON l.company_id = comp.id::text

LEFT JOIN user_schema.contacts cont
    ON l.contact_id = cont.id::text

LEFT JOIN user_schema.locations loc
    ON l.location_id = loc.id::text

LEFT JOIN user_schema.users deal_owner
    ON l.deal_owner_id = deal_owner.id::text

LEFT JOIN user_schema.users assign_to
    ON l.assign_to_id = assign_to.id::text
	
LEFT JOIN user_schema.users created_user
    ON l.created_by = created_user.id

LEFT JOIN user_schema.users updated_user
    ON l.updated_by = updated_user.id

/* TAGS */
LEFT JOIN job_schema.deal_tags jt
    ON jt.deal_id = l.id

/* PIPELINE */
LEFT JOIN job_schema.deal_settings_pipelines pipeline
    ON pipeline.id = l.pipeline_setting_id

LEFT JOIN job_schema.deal_settings_pipeline_stages pipeline_stage
    ON pipeline_stage.id = l.pipeline_stage_id

/* forms */
LEFT JOIN public.mv_deal_forms_agg forms
    ON forms.deal_id = l.id

/* CUSTOM FIELDS (LATERAL) */
LEFT JOIN LATERAL (
    SELECT jsonb_agg(
        jsonb_build_object(
            'id', cf.id,
            'customfield_id', cf.customfield_id,
            'field_name', cf.field_name,
            'field_label', cf.field_label,
            'field_type', cf.field_type,
            'required', cf.required,
            'value', cf.value,
            'value_json', cf.value_json,
            'value_date', cf.value_date,
            'value_time', cf.value_time,
            'editor', cf.editor,
            'selected_options', cf.selected_options,
            'searchable_value', cf.searchable_value
        )
    ) AS custom_fields
    FROM public.mv_deal_custom_fields cf
    WHERE cf.deal_id = l.id
) cf_agg ON true

/* ACTIVE FOLLOWUP DATES (grouped once, not per row) */
LEFT JOIN (
    SELECT fu.deal_id, array_agg(
        fu.date
        ORDER BY
            CASE WHEN fu.date >= CURRENT_DATE THEN 0 ELSE 1 END,
            fu.date
    ) AS active_followup_dates
    FROM job_schema.followups fu
    WHERE fu.status = 'active'
      AND fu.is_followup_completed = false
      AND fu.date IS NOT NULL
    GROUP BY fu.deal_id
) fu_agg ON fu_agg.deal_id = l.id

WHERE l.status NOT IN ('deleted', 'draft')

GROUP BY
    l.id,
    l.deal_no,
    l.prefix,
    l.prefix_number,
    l.number,
    l.reference,
    l.converted_customer_id,
    l.showing_phone_number,
    l.last_comment_id,
    l.expected_closing_date,
    l.pipeline_order,
    l.follow_up_reminder,
    l.follow_up_reminder_date,
    l.follow_up_reminder_text,
    l.follow_up_reminder_email,
    l.follow_up_reminder_whatsapp,
    pipeline_stage.color,
    pipeline_stage.probability,
    pipeline_stage.is_terminal,
    l.customer_type,
    l.company_id,
    comp.name,
    l.contact_id,
    cont.name,
    l.name,
    l.description,
    l.email,
    l.phone_number,
    l.country_code,
    l.deal_value,
    l.is_converted_customer,
    l.last_comment,
    l.status,
    l.location_id,
    loc.name,
    l.priority_id,
    pr.option,
    l.deal_status_id,
    ls.option,
    ls.color_code,
    l.pipeline_setting_id,
    pipeline.name,
    l.pipeline_stage_id,
    pipeline_stage.name,
    l.follow_up_date,
    l.follow_up_time,
    l.deal_owner_id,
	deal_owner.name,
    l.assign_to_id,
	assign_to.name,
    l.tenant_id,
    l.workspace_id,
    l.created_by,
    l.updated_by,
    l.created_at,
    l.updated_at,
    created_user.name,
    updated_user.name,
    forms.form_names,
    forms.form_ids,
    forms.assign_forms,
    cf_agg.custom_fields,
    fu_agg.active_followup_dates,

    l.created_location,
    l.created_latitude,
    l.created_longitude,


    l.deal_location,
    l.deal_location_latitude,
    l.deal_location_longitude;


CREATE UNIQUE INDEX idx_mv_deals_pk
ON public.mv_deals(id);

CREATE INDEX idx_mv_deals_tenant_workspace
ON public.mv_deals(tenant_id, workspace_id);

CREATE INDEX idx_mv_deals_deal_no
ON public.mv_deals(deal_no);

CREATE INDEX idx_mv_deals_company
ON public.mv_deals(company_id);

CREATE INDEX idx_mv_deals_contact
ON public.mv_deals(contact_id);

CREATE INDEX idx_mv_deals_status
ON public.mv_deals(status);

CREATE INDEX idx_mv_deals_priority
ON public.mv_deals(priority_id);

CREATE INDEX idx_mv_deals_created_at
ON public.mv_deals(created_at);

CREATE INDEX idx_mv_deals_updated_at
ON public.mv_deals(updated_at);

CREATE INDEX idx_mv_deals_tags_gin
ON public.mv_deals
USING gin (tags);



-- GRANT USAGE ON SCHEMA job_schema TO reporting_user;

-- GRANT SELECT ON job_schema.deals TO reporting_user;
-- RESET ROLE;
-- GRANT USAGE ON SCHEMA job_schema TO reporting_user;

-- GRANT SELECT ON job_schema.deal_defaultfield_option TO reporting_user;


RESET ROLE;

-- ==========================================================================
-- MODULE: VISIT
-- ==========================================================================

-- ---- Tracking/Visit/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_visit_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM tracking_schema.visit_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as visit_id,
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
    
FROM tracking_schema.visit_customfield_value ccfv
INNER JOIN tracking_schema.visit_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN tracking_schema.visits c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';

-- Indexes for custom fields
CREATE INDEX idx_mv_visits_cf_visit_id ON public.mv_visit_custom_fields(visit_id);
CREATE INDEX idx_mv_visits_cf_tenant_workspace ON public.mv_visit_custom_fields(tenant_id, workspace_id);
CREATE INDEX idx_mv_visits_cf_customfield_id ON public.mv_visit_custom_fields(customfield_id);
CREATE INDEX idx_mv_visits_cf_field_name ON public.mv_visit_custom_fields(field_name);
CREATE INDEX idx_mv_visits_cf_field_type ON public.mv_visit_custom_fields(field_type);
CREATE INDEX idx_mv_visits_cf_value ON public.mv_visit_custom_fields(value);
CREATE INDEX idx_mv_visits_cf_value_date ON public.mv_visit_custom_fields(value_date);
CREATE INDEX idx_mv_visits_cf_searchable_gin ON public.mv_visit_custom_fields 
    USING gin(to_tsvector('simple', searchable_value));
CREATE INDEX idx_mv_visits_cf_selected_options_gin ON public.mv_visit_custom_fields 
    USING gin(selected_options);

-- Composite indexes for common query patterns
CREATE INDEX idx_mv_visits_cf_visit_field ON public.mv_visit_custom_fields(visit_id, field_name);
CREATE INDEX idx_mv_visits_cf_workspace_field_value ON public.mv_visit_custom_fields(workspace_id, field_name, value);

-- ---- Tracking/Visit/visit.sql ----
CREATE MATERIALIZED VIEW public.mv_visits AS
SELECT 
    v.id,

    -- --------------------
    -- Customer Info
    -- --------------------
    v.customer_type,
    v.company_id,
    comp.name AS company_name,
    v.contact_id,
    cont.name AS contact_name,
    v.lead_id,
    l.name AS lead_name,

    -- --------------------
    -- User Info
    -- --------------------
    v.user_id,
    u.name AS user_name,

    -- --------------------
    -- Visit Info
    -- --------------------
    v.deal_id,
    v.job_id,
    v.route_id,
    v.task_id,
    v.visit_purpose,
    v.from_location,
    v.from_location_latitude,
    v.from_location_longitude,
    v.to_location,
    v.to_location_latitude,
    v.to_location_longitude,
    v.remarks,
    v.start_date,
    v.start_time,
    v.visit_hours,
    v.visit_minutes,
    v.visit_type,
    v.end_date,
    v.end_time,
    v.scheduled_start_date,
    v.scheduled_start_time,
    v.scheduled_end_date,
    v.scheduled_end_time,
    v.visit_status,
    v.is_cancelled,
    v.is_approved,
    v.recurring_id,
    v.visit_no,
    v.prefix,
    v.prefix_number,
    v.number,
    v.timer_spent,
    v.timer_type,
    v.timer_last_updated,
    v.scheduled_visit_location,
    v.scheduled_visit_location_latitude,
    v.scheduled_visit_location_longitude,
    v.scheduled_visit_description,
    v.scheduled_visit_schedule,

    -- --------------------
    -- Meta
    -- --------------------
    v.status,
    v.created_at,
    v.updated_at,
    v.created_by,
    v.updated_by,
    v.workspace_id,
    v.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    -- --------------------
    -- Custom Fields
    -- --------------------
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM tracking_schema.visits v

-- --------------------
-- Customer joins
-- --------------------
LEFT JOIN job_schema.leads l
    ON v.lead_id = l.id::text
    AND l.status = 'active'

LEFT JOIN user_schema.contacts cont
    ON v.contact_id = cont.id::text

LEFT JOIN user_schema.companies comp
    ON v.company_id = comp.id::text

-- --------------------
-- User joins
-- --------------------
LEFT JOIN user_schema.users u
    ON v.user_id = u.id::text

LEFT JOIN user_schema.users created_user
    ON v.created_by = created_user.id

LEFT JOIN user_schema.users updated_user
    ON v.updated_by = updated_user.id

-- --------------------
-- Custom fields (LATERAL)
-- --------------------
LEFT JOIN LATERAL (
    SELECT jsonb_agg(
        jsonb_build_object(
            'id', cf.id,
            'customfield_id', cf.customfield_id,
            'field_name', cf.field_name,
            'field_label', cf.field_label,
            'field_type', cf.field_type,
            'required', cf.required,
            'value', cf.value,
            'value_json', cf.value_json,
            'value_date', cf.value_date,
            'value_time', cf.value_time,
            'selected_options', cf.selected_options,
            'searchable_value', cf.searchable_value,
            'editor', cf.editor
        )
        ORDER BY cf.field_name
    ) AS custom_fields
    FROM public.mv_visit_custom_fields cf
    WHERE cf.visit_id = v.id
      AND cf.tenant_id = v.tenant_id
      AND cf.workspace_id = v.workspace_id
) cf_agg ON true

WHERE v.status NOT IN ('deleted', 'draft');


-- ==========================================================================
-- MODULE: TRIP
-- ==========================================================================

-- ---- Tracking/Trip/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_trip_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM tracking_schema.trip_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as trip_id,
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
    
FROM tracking_schema.trip_customfield_value ccfv
INNER JOIN tracking_schema.trip_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN tracking_schema.trips c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';

-- Indexes for custom fields
CREATE INDEX idx_mv_trips_cf_trip_id ON public.mv_trip_custom_fields(trip_id);
CREATE INDEX idx_mv_trips_cf_tenant_workspace ON public.mv_trip_custom_fields(tenant_id, workspace_id);
CREATE INDEX idx_mv_trips_cf_customfield_id ON public.mv_trip_custom_fields(customfield_id);
CREATE INDEX idx_mv_trips_cf_field_name ON public.mv_trip_custom_fields(field_name);
CREATE INDEX idx_mv_trips_cf_field_type ON public.mv_trip_custom_fields(field_type);
CREATE INDEX idx_mv_trips_cf_value ON public.mv_trip_custom_fields(value);
CREATE INDEX idx_mv_trips_cf_value_date ON public.mv_trip_custom_fields(value_date);
CREATE INDEX idx_mv_trips_cf_searchable_gin ON public.mv_trip_custom_fields 
    USING gin(to_tsvector('simple', searchable_value));
CREATE INDEX idx_mv_trips_cf_selected_options_gin ON public.mv_trip_custom_fields 
    USING gin(selected_options);

-- Composite indexes for common query patterns
CREATE INDEX idx_mv_trips_cf_trip_field ON public.mv_trip_custom_fields(trip_id, field_name);
CREATE INDEX idx_mv_trips_cf_workspace_field_value ON public.mv_trip_custom_fields(workspace_id, field_name, value);

-- ---- Tracking/Trip/trip.sql ----
CREATE MATERIALIZED VIEW public.mv_trips AS
SELECT 
    v.id,

    -- --------------------
    -- Customer Info
    -- --------------------
    v.customer_type,
    v.company_id,
    comp.name AS company_name,
    v.contact_id,
    cont.name AS contact_name,
    v.lead_id,
    l.name AS lead_name,

    -- --------------------
    -- User Info
    -- --------------------
    v.user_id,
    u.name AS user_name,

    -- --------------------
    -- Visit Info
    -- --------------------
    v.deal_id,
    v.job_id,
    v.route_id,
    v.task_id,

    v.trip_purpose,
    v.from_location,
    v.from_location_latitude,
    v.from_location_longitude,
    v.to_location,
    v.to_location_latitude,
    v.to_location_longitude,
    v.remarks,
    
    v.start_date,
    v.start_time,
    v.total_km,
    v.travel_hours,
    v.travel_minutes,
    v.trip_type,
    v.end_date,
    v.end_time,
    v.trip_status,
    v.is_full_day,
    v.idle_duration,
    v.is_cancelled,

    -- --------------------
    -- Meta
    -- --------------------
    v.status,
    v.created_at,
    v.updated_at,
    v.created_by,
    v.updated_by,
    v.workspace_id,
    v.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    -- --------------------
    -- Custom Fields
    -- --------------------
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM tracking_schema.trips v

-- --------------------
-- Customer joins
-- --------------------
LEFT JOIN job_schema.leads l
    ON v.lead_id = l.id::text
    AND l.status = 'active'

LEFT JOIN user_schema.contacts cont
    ON v.contact_id = cont.id::text

LEFT JOIN user_schema.companies comp
    ON v.company_id = comp.id::text

-- --------------------
-- User joins
-- --------------------
LEFT JOIN user_schema.users u
    ON v.user_id = u.id::text

LEFT JOIN user_schema.users created_user
    ON v.created_by = created_user.id

LEFT JOIN user_schema.users updated_user
    ON v.updated_by = updated_user.id

-- --------------------
-- Custom fields (LATERAL)
-- --------------------
LEFT JOIN LATERAL (
    SELECT jsonb_agg(
        jsonb_build_object(
            'id', cf.id,
            'customfield_id', cf.customfield_id,
            'field_name', cf.field_name,
            'field_label', cf.field_label,
            'field_type', cf.field_type,
            'required', cf.required,
            'value', cf.value,
            'value_json', cf.value_json,
            'value_date', cf.value_date,
            'value_time', cf.value_time,
            'selected_options', cf.selected_options,
            'searchable_value', cf.searchable_value,
            'editor', cf.editor
        )
        ORDER BY cf.field_name
    ) AS custom_fields
    FROM public.mv_trip_custom_fields cf
    WHERE cf.trip_id = v.id
      AND cf.tenant_id = v.tenant_id
      AND cf.workspace_id = v.workspace_id
) cf_agg ON true

WHERE v.status NOT IN ('deleted', 'draft');


-- ==========================================================================
-- MODULE: ATTENDANCE
-- ==========================================================================

-- ---- Tracking/Attandence/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_attendance_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM tracking_schema.attendance_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as attendance_id,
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
    
FROM tracking_schema.attendance_customfield_value ccfv
INNER JOIN tracking_schema.attendance_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN tracking_schema.attendances c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';

-- Indexes for custom fields
CREATE INDEX idx_mv_attendances_cf_attendance_id ON public.mv_attendance_custom_fields(attendance_id);
CREATE INDEX idx_mv_attendances_cf_tenant_workspace ON public.mv_attendance_custom_fields(tenant_id, workspace_id);
CREATE INDEX idx_mv_attendances_cf_customfield_id ON public.mv_attendance_custom_fields(customfield_id);
CREATE INDEX idx_mv_attendances_cf_field_name ON public.mv_attendance_custom_fields(field_name);
CREATE INDEX idx_mv_attendances_cf_field_type ON public.mv_attendance_custom_fields(field_type);
CREATE INDEX idx_mv_attendances_cf_value ON public.mv_attendance_custom_fields(value);
CREATE INDEX idx_mv_attendances_cf_value_date ON public.mv_attendance_custom_fields(value_date);
CREATE INDEX idx_mv_attendances_cf_searchable_gin ON public.mv_attendance_custom_fields 
    USING gin(to_tsvector('simple', searchable_value));
CREATE INDEX idx_mv_attendances_cf_selected_options_gin ON public.mv_attendance_custom_fields 
    USING gin(selected_options);

-- Composite indexes for common query patterns
CREATE INDEX idx_mv_attendances_cf_attendance_field ON public.mv_attendance_custom_fields(attendance_id, field_name);
CREATE INDEX idx_mv_attendances_cf_workspace_field_value ON public.mv_attendance_custom_fields(workspace_id, field_name, value);

-- ---- Tracking/Attandence/attandence.sql ----
CREATE MATERIALIZED VIEW public.mv_attendances AS
SELECT 
    a.id,

    a.attendance_status,
    a.attendance_type,

    a.user_id,
    u.name AS user_name,

    a.date,
    a.clock_in_time,
    a.clock_out_time,

    a.clock_in_location,
    a.clock_in_latitude,
    a.clock_in_longitude,

    a.clock_out_location,
    a.clock_out_latitude,
    a.clock_out_longitude,

    a.is_auto_clockout,

    a.remarks,
    a.selfie_image,
    a.device,

    -- --------------------
    -- Meta
    -- --------------------
    a.status,
    a.created_at,
    a.updated_at,
    a.created_by,
    a.updated_by,
    a.workspace_id,
    a.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    -- --------------------
    -- Custom Fields
    -- --------------------
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM tracking_schema.attendances a

-- --------------------
-- User joins
-- --------------------
LEFT JOIN user_schema.users u
    ON a.user_id = u.id

LEFT JOIN user_schema.users created_user
    ON a.created_by = created_user.id

LEFT JOIN user_schema.users updated_user
    ON a.updated_by = updated_user.id

-- --------------------
-- Custom fields (LATERAL)
-- --------------------
LEFT JOIN LATERAL (
    SELECT jsonb_agg(
        jsonb_build_object(
            'id', cf.id,
            'customfield_id', cf.customfield_id,
            'field_name', cf.field_name,
            'field_label', cf.field_label,
            'field_type', cf.field_type,
            'required', cf.required,
            'value', cf.value,
            'value_json', cf.value_json,
            'value_date', cf.value_date,
            'value_time', cf.value_time,
            'selected_options', cf.selected_options,
            'searchable_value', cf.searchable_value,
            'editor', cf.editor
        )
        ORDER BY cf.field_name
    ) AS custom_fields
    FROM public.mv_attendance_custom_fields cf
    WHERE cf.attendance_id = a.id
      AND cf.tenant_id = a.tenant_id
      AND cf.workspace_id = a.workspace_id
) cf_agg ON true

WHERE a.status NOT IN ('deleted', 'draft');


-- ==========================================================================
-- MODULE: ESTIMATE
-- ==========================================================================

-- ---- Accounting/Estimate/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_estimate_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM accounting_schema.estimate_customfield_option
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
    
FROM accounting_schema.estimate_customfield_value ccfv
INNER JOIN accounting_schema.estimate_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN accounting_schema.estimates c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';


CREATE INDEX idx_mv_estimate_cf_estimate_id
ON public.mv_estimate_custom_fields(estimate_id);

CREATE INDEX idx_mv_estimate_cf_customfield_id
ON public.mv_estimate_custom_fields(customfield_id);

CREATE INDEX idx_mv_estimate_cf_tenant_workspace
ON public.mv_estimate_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_estimate_cf_field_name
ON public.mv_estimate_custom_fields(field_name);

CREATE INDEX idx_mv_estimate_cf_field_type
ON public.mv_estimate_custom_fields(field_type);

CREATE INDEX idx_mv_estimate_cf_value
ON public.mv_estimate_custom_fields(value);

CREATE INDEX idx_mv_estimate_cf_value_date
ON public.mv_estimate_custom_fields(value_date);

CREATE INDEX idx_mv_estimate_cf_searchable_gin
ON public.mv_estimate_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_estimate_cf_selected_options_gin
ON public.mv_estimate_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_estimate_cf_estimate_field
ON public.mv_estimate_custom_fields(estimate_id, field_name);

CREATE INDEX idx_mv_estimate_cf_workspace_field_value
ON public.mv_estimate_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_estimate_cf_unique
ON public.mv_estimate_custom_fields(estimate_id, customfield_id);

-- ---- Accounting/Estimate/custom_field_summary.sql ----
CREATE MATERIALIZED VIEW public.mv_estimate_summary_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM accounting_schema.estimate_summary_customfield_option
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
    
FROM accounting_schema.estimate_summary_customfield_value ccfv
INNER JOIN accounting_schema.estimate_summary_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN accounting_schema.estimates c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';


CREATE INDEX idx_mv_estimate_summary_cf_estimate_id
ON public.mv_estimate_summary_custom_fields(estimate_id);

CREATE INDEX idx_mv_estimate_summary_cf_customfield_id
ON public.mv_estimate_summary_custom_fields(customfield_id);

CREATE INDEX idx_mv_estimate_summary_cf_tenant_workspace
ON public.mv_estimate_summary_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_estimate_summary_cf_field_name
ON public.mv_estimate_summary_custom_fields(field_name);

CREATE INDEX idx_mv_estimate_summary_cf_field_type
ON public.mv_estimate_summary_custom_fields(field_type);

CREATE INDEX idx_mv_estimate_summary_cf_value
ON public.mv_estimate_summary_custom_fields(value);

CREATE INDEX idx_mv_estimate_summary_cf_value_date
ON public.mv_estimate_summary_custom_fields(value_date);

CREATE INDEX idx_mv_estimate_summary_cf_searchable_gin
ON public.mv_estimate_summary_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_estimate_summary_cf_selected_options_gin
ON public.mv_estimate_summary_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_estimate_summary_cf_estimate_summary_field
ON public.mv_estimate_summary_custom_fields(estimate_id, field_name);

CREATE INDEX idx_mv_estimate_summary_cf_workspace_field_value
ON public.mv_estimate_summary_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_estimate_summary_cf_unique
ON public.mv_estimate_summary_custom_fields(estimate_id, customfield_id);

-- ---- Accounting/Estimate/custom_field_secondary.sql ----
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

-- ---- Accounting/Estimate/estimate.sql ----
CREATE MATERIALIZED VIEW public.mv_estimates AS
SELECT
    e.id,
    e.encrypted_id,

    e.customer_type,
    e.company_id,
    comp.name AS company_name,
    e.contact_id,
    cont.name AS contact_name,
    e.lead_id,
    l.name AS lead_name,

    e.job_id,
    e.deal_id,
    e.location_id,
    loc.name AS primary_location_name,

    e.status_id,
    stat.option AS status_name,
    stat.slug AS status_slug,

    e.sales_person_id,
    sales_person.name AS sales_person_name,

    e.estimate_owner_id,
    estimate_owner.name AS estimate_owner_name,

    e.shipping_address,
    e.same_as_billing_address,
    e.shipping_location,
    e.shipping_latitude,
    e.shipping_longitude,
    e.shipping_address_line_1,
    e.shipping_address_line_2,
    e.shipping_address_city,
    e.shipping_address_state,
    e.shipping_address_country,
    e.shipping_address_zipcode,
    e.billing_location,
    e.billing_latitude,
    e.billing_longitude,
    e.billing_address_line_1,
    e.billing_address_line_2,
    e.billing_address_city,
    e.billing_address_state,
    e.billing_address_country,
    e.billing_address_zipcode,

    e.prefix,
    e.prefix_number,
    e.number,
    e.estimate_no,
    e.estimate_type_id,
    e.delivery_challan_prefix,
    e.delivery_challan_number,
    e.delivery_challan_no,

    e.original_estimate_id,
    e.revised_from_id,
    e.revision_number,
    e.is_latest_revision,

    e.signature_file,
    e.acceptance_method,
    e.acceptance_name,
    e.acceptance_phone,
    e.acceptance_designation,
    e.accepted_date,

    e.expiry_date,
    e.created_date,
    e.reference,
    e.title,
    e.customer_notes,
    e.terms_and_condition_note,

    e.discount_type,
    e.discount,
    e.sub_total,
    e.total,
    e.is_round_off,
    e.round_off_amount,
    e.paid_amount,
    e.due_amount,

    e.first_reminder_sent,
    e.second_reminder_sent,
    e.final_reminder_sent,
    e.reminder,
    e.reminder_start_date,
    e.reminder_end_date,
    e.reminder_frequency,
    e.reminder_last_sent_at,

    e.template_id,
    e.report_url,
    e.report_updated_at,

    e.terms_and_condition_setting_id,
    term.name AS terms_and_condition_name,

    e.priority_id,
    pr.option AS priority_name,

    e.tenant_id,
    e.workspace_id,
    e.created_by,
    e.updated_by,
    e.updated_at,
    e.created_at,
    e.status,

    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields,
    COALESCE(cf_summary_agg.summary_custom_fields, '[]'::jsonb) AS summary_custom_fields,
    COALESCE(cf_secondary_agg.secondary_custom_fields, '[]'::jsonb) AS secondary_custom_fields

FROM accounting_schema.estimates e

LEFT JOIN accounting_schema.estimate_defaultfield_option stat
    ON stat.id = e.status_id AND stat.status = 'active'

LEFT JOIN accounting_schema.estimate_defaultfield_option pr
    ON pr.id = e.priority_id AND pr.status = 'active'

LEFT JOIN accounting_schema.estimate_terms_and_condition_settings term
    ON term.id = e.terms_and_condition_setting_id AND term.status = 'active'

LEFT JOIN user_schema.companies comp ON e.company_id = comp.id::text
LEFT JOIN user_schema.contacts cont ON e.contact_id = cont.id::text
LEFT JOIN user_schema.locations loc ON e.location_id = loc.id::text
LEFT JOIN job_schema.leads l ON e.lead_id = l.id::text AND l.status = 'active'

LEFT JOIN user_schema.users created_user ON e.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON e.updated_by = updated_user.id
LEFT JOIN user_schema.users sales_person ON e.sales_person_id = sales_person.id::text
LEFT JOIN user_schema.users estimate_owner ON e.estimate_owner_id = estimate_owner.id::text

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cf.*)) AS custom_fields
    FROM public.mv_estimate_custom_fields cf
    WHERE cf.estimate_id = e.id
) cf_agg ON true

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cfs.*)) AS summary_custom_fields
    FROM public.mv_estimate_summary_custom_fields cfs
    WHERE cfs.estimate_id = e.id
) cf_summary_agg ON true

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cfs.*)) AS secondary_custom_fields
    FROM public.mv_estimate_secondary_custom_fields cfs
    WHERE cfs.estimate_id = e.id
) cf_secondary_agg ON true

WHERE e.status NOT IN ('DELETED', 'DRAFT');

CREATE UNIQUE INDEX idx_mv_estimates_pk
ON public.mv_estimates(id);

CREATE INDEX idx_mv_estimates_tenant_workspace
ON public.mv_estimates(tenant_id, workspace_id);

CREATE INDEX idx_mv_estimates_estimate_no
ON public.mv_estimates(estimate_no);

CREATE INDEX idx_mv_estimates_encrypted_id
ON public.mv_estimates(encrypted_id);

CREATE INDEX idx_mv_estimates_company
ON public.mv_estimates(company_id);

CREATE INDEX idx_mv_estimates_contact
ON public.mv_estimates(contact_id);

CREATE INDEX idx_mv_estimates_lead
ON public.mv_estimates(lead_id);

CREATE INDEX idx_mv_estimates_status_id
ON public.mv_estimates(status_id);

CREATE INDEX idx_mv_estimates_priority
ON public.mv_estimates(priority_id);

CREATE INDEX idx_mv_estimates_sales_person
ON public.mv_estimates(sales_person_id);


-- ==========================================================================
-- MODULE: INVOICE
-- ==========================================================================

-- ---- Accounting/Invoice/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_invoice_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM accounting_schema.invoice_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as invoice_id,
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
    
FROM accounting_schema.invoice_customfield_value ccfv
INNER JOIN accounting_schema.invoice_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN accounting_schema.invoices c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';


CREATE INDEX idx_mv_invoice_cf_invoice_id
ON public.mv_invoice_custom_fields(invoice_id);

CREATE INDEX idx_mv_invoice_cf_customfield_id
ON public.mv_invoice_custom_fields(customfield_id);

CREATE INDEX idx_mv_invoice_cf_tenant_workspace
ON public.mv_invoice_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_invoice_cf_field_name
ON public.mv_invoice_custom_fields(field_name);

CREATE INDEX idx_mv_invoice_cf_field_type
ON public.mv_invoice_custom_fields(field_type);

CREATE INDEX idx_mv_invoice_cf_value
ON public.mv_invoice_custom_fields(value);

CREATE INDEX idx_mv_invoice_cf_value_date
ON public.mv_invoice_custom_fields(value_date);

CREATE INDEX idx_mv_invoice_cf_searchable_gin
ON public.mv_invoice_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_invoice_cf_selected_options_gin
ON public.mv_invoice_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_invoice_cf_invoice_field
ON public.mv_invoice_custom_fields(invoice_id, field_name);

CREATE INDEX idx_mv_invoice_cf_workspace_field_value
ON public.mv_invoice_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_invoice_cf_unique
ON public.mv_invoice_custom_fields(invoice_id, customfield_id);

-- ---- Accounting/Invoice/custom_field_summary.sql ----
CREATE MATERIALIZED VIEW public.mv_invoice_summary_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM accounting_schema.invoice_summary_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as invoice_id,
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
    
FROM accounting_schema.invoice_summary_customfield_value ccfv
INNER JOIN accounting_schema.invoice_summary_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN accounting_schema.invoices c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';


CREATE INDEX idx_mv_invoice_summary_cf_invoice_id
ON public.mv_invoice_summary_custom_fields(invoice_id);

CREATE INDEX idx_mv_invoice_summary_cf_customfield_id
ON public.mv_invoice_summary_custom_fields(customfield_id);

CREATE INDEX idx_mv_invoice_summary_cf_tenant_workspace
ON public.mv_invoice_summary_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_invoice_summary_cf_field_name
ON public.mv_invoice_summary_custom_fields(field_name);

CREATE INDEX idx_mv_invoice_summary_cf_field_type
ON public.mv_invoice_summary_custom_fields(field_type);

CREATE INDEX idx_mv_invoice_summary_cf_value
ON public.mv_invoice_summary_custom_fields(value);

CREATE INDEX idx_mv_invoice_summary_cf_value_date
ON public.mv_invoice_summary_custom_fields(value_date);

CREATE INDEX idx_mv_invoice_summary_cf_searchable_gin
ON public.mv_invoice_summary_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_invoice_summary_cf_selected_options_gin
ON public.mv_invoice_summary_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_invoice_summary_cf_invoice_summary_field
ON public.mv_invoice_summary_custom_fields(invoice_id, field_name);

CREATE INDEX idx_mv_invoice_summary_cf_workspace_field_value
ON public.mv_invoice_summary_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_invoice_summary_cf_unique
ON public.mv_invoice_summary_custom_fields(invoice_id, customfield_id);

-- ---- Accounting/Invoice/custom_field_secondary.sql ----
CREATE MATERIALIZED VIEW public.mv_invoice_secondary_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM accounting_schema.invoice_secondary_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as invoice_id,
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
    
FROM accounting_schema.invoice_secondary_customfield_value ccfv
INNER JOIN accounting_schema.invoice_secondary_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN accounting_schema.invoices c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';


CREATE INDEX idx_mv_invoice_secondary_cf_invoice_id
ON public.mv_invoice_secondary_custom_fields(invoice_id);

CREATE INDEX idx_mv_invoice_secondary_cf_customfield_id
ON public.mv_invoice_secondary_custom_fields(customfield_id);

CREATE INDEX idx_mv_invoice_secondary_cf_tenant_workspace
ON public.mv_invoice_secondary_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_invoice_secondary_cf_field_name
ON public.mv_invoice_secondary_custom_fields(field_name);

CREATE INDEX idx_mv_invoice_secondary_cf_field_type
ON public.mv_invoice_secondary_custom_fields(field_type);

CREATE INDEX idx_mv_invoice_secondary_cf_value
ON public.mv_invoice_secondary_custom_fields(value);

CREATE INDEX idx_mv_invoice_secondary_cf_value_date
ON public.mv_invoice_secondary_custom_fields(value_date);

CREATE INDEX idx_mv_invoice_secondary_cf_searchable_gin
ON public.mv_invoice_secondary_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_invoice_secondary_cf_selected_options_gin
ON public.mv_invoice_secondary_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_invoice_secondary_cf_invoice_secondary_field
ON public.mv_invoice_secondary_custom_fields(invoice_id, field_name);

CREATE INDEX idx_mv_invoice_secondary_cf_workspace_field_value
ON public.mv_invoice_secondary_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_invoice_secondary_cf_unique
ON public.mv_invoice_secondary_custom_fields(invoice_id, customfield_id);

-- ---- Accounting/Invoice/payments.sql ----
CREATE MATERIALIZED VIEW public.mv_invoice_payments_agg AS
SELECT 
    inv.invoice_id,
    string_agg(pm.name, ', ' ORDER BY pm.name) as payment_method_names,
    string_agg(pm.payment_category, ', ' ORDER BY pm.payment_category) as payment_method_payment_categorys,
    array_agg(
	    pm.id::text
	) AS payment_method_ids,

    jsonb_agg(
        DISTINCT jsonb_build_object(
            'payment_method_id', inv.payment_method_id,
            'payment_type', inv.payment_type,
            'paid_date', inv.paid_date,
            'paid_amount', inv.paid_amount,
            'reference', inv.reference,
            'payment_category',pm.payment_category,
            'name',pm.name
        )
    ) as invoice_payments
    
FROM accounting_schema.invoice_payments inv
LEFT JOIN accounting_schema.payment_methods pm 
    ON inv.payment_method_id = pm.id 
    AND pm.status = 'active'
WHERE inv.status = 'active'
GROUP BY inv.invoice_id;

-- ---- Accounting/Invoice/invoice.sql ----
CREATE MATERIALIZED VIEW public.mv_invoices AS
SELECT
    inv.id,
    inv.encrypted_id,

    inv.customer_type,
    inv.company_id,
    comp.name AS company_name,
    inv.contact_id,
    cont.name AS contact_name,

    inv.job_id,
    inv.amc_id,
    inv.location_id,
    loc.name AS primary_location_name,

    inv.status_id,
    stat.option AS status_name,

    inv.invoice_owner_id,
    invoice_owner.name AS invoice_owner_name,

    inv.invoice_type,
    inv.invoice_type_id,
    inv.invoice_mode,
    inv.billing_type,
    inv.is_recurring_invoice,

    inv.shipping_address,
    inv.same_as_billing_address,
    inv.shipping_location,
    inv.shipping_latitude,
    inv.shipping_longitude,
    inv.shipping_address_line_1,
    inv.shipping_address_line_2,
    inv.shipping_address_city,
    inv.shipping_address_state,
    inv.shipping_address_country,
    inv.shipping_address_zipcode,
    inv.billing_location,
    inv.billing_latitude,
    inv.billing_longitude,
    inv.billing_address_line_1,
    inv.billing_address_line_2,
    inv.billing_address_city,
    inv.billing_address_state,
    inv.billing_address_country,
    inv.billing_address_zipcode,

    inv.prefix,
    inv.prefix_number,
    inv.number,
    inv.invoice_no,
    inv.delivery_challan_prefix,
    inv.delivery_challan_number,
    inv.delivery_challan_no,

    inv.due_date,
    inv.created_date,
    inv.reference,
    inv.title,
    inv.customer_notes,
    inv.terms_and_condition_note,

    inv.discount_type,
    inv.discount,
    inv.sub_total,
    inv.total,
    inv.is_round_off,
    inv.round_off_amount,
    inv.paid_amount,
    inv.due_amount,

    inv.first_reminder_sent,
    inv.second_reminder_sent,
    inv.final_reminder_sent,
    inv.upcoming_due_reminder_sent,
    inv.send_reminder_before_due_days,
    inv.notification_channels,
    inv.send_copy_to_internal_users,
    inv.select_users_to_send_copy,

    inv.template_id,
    inv.report_url,
    inv.report_updated_at,

    inv.terms_and_condition_setting_id,
    term.name AS terms_and_condition_name,

    inv.priority_id,
    pr.option AS priority_name,

    inv.tenant_id,
    inv.workspace_id,
    inv.created_by,
    inv.updated_by,
    inv.updated_at,
    inv.created_at,
    inv.status,

    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    payments.payment_method_names,
    payments.payment_method_payment_categorys,
    payments.payment_method_ids,
    payments.invoice_payments,

    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields,
    COALESCE(cf_summary_agg.summary_custom_fields, '[]'::jsonb) AS summary_custom_fields,
    COALESCE(cf_secondary_agg.secondary_custom_fields, '[]'::jsonb) AS secondary_custom_fields

FROM accounting_schema.invoices inv

LEFT JOIN accounting_schema.invoice_defaultfield_option stat
    ON stat.id = inv.status_id AND stat.status = 'active'

LEFT JOIN accounting_schema.invoice_defaultfield_option pr
    ON pr.id = inv.priority_id AND pr.status = 'active'

LEFT JOIN accounting_schema.invoice_terms_and_condition_settings term
    ON term.id = inv.terms_and_condition_setting_id AND term.status = 'active'

LEFT JOIN user_schema.companies comp ON inv.company_id = comp.id::text
LEFT JOIN user_schema.contacts cont ON inv.contact_id = cont.id::text
LEFT JOIN user_schema.locations loc ON inv.location_id = loc.id::text

LEFT JOIN user_schema.users created_user ON inv.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON inv.updated_by = updated_user.id
LEFT JOIN user_schema.users invoice_owner ON inv.invoice_owner_id = invoice_owner.id::text
LEFT JOIN public.mv_invoice_payments_agg payments ON payments.invoice_id = inv.id

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cf.*)) AS custom_fields
    FROM public.mv_invoice_custom_fields cf
    WHERE cf.invoice_id = inv.id
) cf_agg ON true

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cfs.*)) AS summary_custom_fields
    FROM public.mv_invoice_summary_custom_fields cfs
    WHERE cfs.invoice_id = inv.id
) cf_summary_agg ON true

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cfs.*)) AS secondary_custom_fields
    FROM public.mv_invoice_secondary_custom_fields cfs
    WHERE cfs.invoice_id = inv.id
) cf_secondary_agg ON true

WHERE inv.status NOT IN ('DELETED', 'DRAFT');

CREATE UNIQUE INDEX idx_mv_invoices_pk
ON public.mv_invoices(id);

CREATE INDEX idx_mv_invoices_tenant_workspace
ON public.mv_invoices(tenant_id, workspace_id);

CREATE INDEX idx_mv_invoices_invoice_no
ON public.mv_invoices(invoice_no);

CREATE INDEX idx_mv_invoices_encrypted_id
ON public.mv_invoices(encrypted_id);

CREATE INDEX idx_mv_invoices_company
ON public.mv_invoices(company_id);

CREATE INDEX idx_mv_invoices_contact
ON public.mv_invoices(contact_id);

CREATE INDEX idx_mv_invoices_status_id
ON public.mv_invoices(status_id);

CREATE INDEX idx_mv_invoices_priority
ON public.mv_invoices(priority_id);

CREATE INDEX idx_mv_invoices_sales_person
ON public.mv_invoices(invoice_owner_id);


-- ==========================================================================
-- MODULE: PARTS AND SERVICE
-- ==========================================================================

-- ---- Accounting/Inventory/custom_field.sql ----
CREATE MATERIALIZED VIEW public.mv_inventory_item_custom_fields AS
-- Fetch the options once (a lookup per value would be a remote query per row)
WITH opts AS MATERIALIZED (
    SELECT customfield_id, array_agg(id::text ORDER BY id) AS ids, array_agg(option ORDER BY id) AS options
    FROM accounting_schema.inventory_item_customfield_option
    WHERE status = 'active'
    GROUP BY customfield_id
)
SELECT 
    ccfv.entity_id as inventory_item_id,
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
    
FROM accounting_schema.inventory_item_customfield_value ccfv
INNER JOIN accounting_schema.inventory_item_customfield ccf 
    ON ccfv.customfield_id = ccf.id
    AND ccf.status = 'active'
LEFT JOIN opts
    ON opts.customfield_id = ccf.id
INNER JOIN accounting_schema.inventory_items c
    ON ccfv.entity_id = c.id
    AND c.status NOT IN ('deleted', 'draft')
WHERE ccfv.status = 'active';


CREATE INDEX idx_mv_inventory_item_cf_inventory_item_id
ON public.mv_inventory_item_custom_fields(inventory_item_id);

CREATE INDEX idx_mv_inventory_item_cf_customfield_id
ON public.mv_inventory_item_custom_fields(customfield_id);

CREATE INDEX idx_mv_inventory_item_cf_tenant_workspace
ON public.mv_inventory_item_custom_fields(tenant_id, workspace_id);

CREATE INDEX idx_mv_inventory_item_cf_field_name
ON public.mv_inventory_item_custom_fields(field_name);

CREATE INDEX idx_mv_inventory_item_cf_field_type
ON public.mv_inventory_item_custom_fields(field_type);

CREATE INDEX idx_mv_inventory_item_cf_value
ON public.mv_inventory_item_custom_fields(value);

CREATE INDEX idx_mv_inventory_item_cf_value_date
ON public.mv_inventory_item_custom_fields(value_date);

CREATE INDEX idx_mv_inventory_item_cf_searchable_gin
ON public.mv_inventory_item_custom_fields
USING gin (to_tsvector('simple', searchable_value));

CREATE INDEX idx_mv_inventory_item_cf_selected_options_gin
ON public.mv_inventory_item_custom_fields
USING gin (selected_options);

CREATE INDEX idx_mv_inventory_item_cf_item_field
ON public.mv_inventory_item_custom_fields(inventory_item_id, field_name);

CREATE INDEX idx_mv_inventory_item_cf_workspace_field_value
ON public.mv_inventory_item_custom_fields(workspace_id, field_name, value);

CREATE UNIQUE INDEX idx_mv_inventory_item_cf_unique
ON public.mv_inventory_item_custom_fields(inventory_item_id, customfield_id);

-- ---- Accounting/Inventory/bundle_products.sql ----
-- One row per bundle item: its component products aggregated
CREATE MATERIALIZED VIEW public.mv_inventory_item_bundle_products_agg AS
SELECT
    bp.inventory_item_id,

    COUNT(*) AS bundle_product_count,
    COALESCE(SUM(bp.qty * bp.unit_cost), 0) AS bundle_total_cost,
    COALESCE(SUM(bp.qty * bp.selling_price), 0) AS bundle_total_selling_price,

    jsonb_agg(
        jsonb_build_object(
            'id', bp.id,
            'item_id', bp.item_id,
            'item_name', comp.item_name,
            'item_type', comp.item_type,
            'inventory_item_detail_and_variant_id', bp.inventory_item_detail_and_variant_id,
            'sku', var.sku,
            'qty', bp.qty,
            'unit_cost', bp.unit_cost,
            'selling_price', bp.selling_price,
            'uom_id', bp.uom_id,
            'is_base_uom', bp.is_base_uom,
            'warehouse_id', bp.warehouse_id,
            'truck_id', bp.truck_id
        )
        ORDER BY comp.item_name, var.sku
    ) AS bundle_products

FROM accounting_schema.inventory_item_bundle_products bp
LEFT JOIN accounting_schema.inventory_items comp
    ON comp.id = bp.item_id
LEFT JOIN accounting_schema.inventory_item_detail_and_variants var
    ON var.id = bp.inventory_item_detail_and_variant_id
WHERE bp.status = 'active'
GROUP BY bp.inventory_item_id;

CREATE UNIQUE INDEX idx_mv_inventory_item_bundle_products_agg_pk
ON public.mv_inventory_item_bundle_products_agg(inventory_item_id);

-- ---- Accounting/Inventory/inventory.sql ----
-- inventory_items + inventory_item_detail_and_variants combined.
-- One row per detail/variant: an item with is_variant = true has several rows,
-- a normal item has one. Items with no detail row still appear once (variant_* NULL).
-- Bundle components are aggregated per item into `bundle_products`.
CREATE MATERIALIZED VIEW public.mv_inventory_items AS
SELECT
    COALESCE(v.id, i.id) AS row_id,   -- unique per row (variant id, or item id when no variant)

    /* ITEM */
    i.id,
    i.item_name,
    i.item_type,
    i.item_category,
    i.show_bundle_item_in_transactions,
    i.allocate_item,

    i.location_id,
    loc.name AS primary_location_name,

    /* VARIANT / DETAIL */
    v.id AS variant_row_id,
    v.is_variant,
    v.variant_id,
    v.sku,
    v.description,
    v.initial_stock_qty,
    v.stock_qty,
    v.minimum_stock_qty,
    (v.stock_qty <= v.minimum_stock_qty) AS is_low_stock,
    v.unit_cost,
    v.selling_price,
    v.qr_code,
    v.generate_qr_code,
    v.tax_id,
    v.hsn_code,
    v.base_uom_id,
    v.initial_warehouse_id,
    v.initial_truck_id,
    COALESCE(tags_agg.tags, ARRAY[]::text[]) AS tags,
    COALESCE(barcodes_agg.barcodes, ARRAY[]::text[]) AS barcodes,

    /* BUNDLE PRODUCTS */
    COALESCE(b.bundle_product_count, 0) AS bundle_product_count,
    COALESCE(b.bundle_total_cost, 0) AS bundle_total_cost,
    COALESCE(b.bundle_total_selling_price, 0) AS bundle_total_selling_price,
    COALESCE(b.bundle_products, '[]'::jsonb) AS bundle_products,

    /* META */
    i.status,
    i.created_at,
    i.updated_at,
    i.created_by,
    i.updated_by,
    i.workspace_id,
    i.tenant_id,
    created_user.name AS created_by_name,
    updated_user.name AS updated_by_name,

    /* CUSTOM FIELDS (item level, repeated on each variant row) */
    COALESCE(cf_agg.custom_fields, '[]'::jsonb) AS custom_fields

FROM accounting_schema.inventory_items i

LEFT JOIN accounting_schema.inventory_item_detail_and_variants v
    ON v.inventory_id = i.id
    AND v.status = 'active'

LEFT JOIN user_schema.locations loc ON i.location_id = loc.id::text
LEFT JOIN user_schema.users created_user ON i.created_by = created_user.id
LEFT JOIN user_schema.users updated_user ON i.updated_by = updated_user.id

LEFT JOIN public.mv_inventory_item_bundle_products_agg b
    ON b.inventory_item_id = i.id

LEFT JOIN (
    SELECT t.inventory_item_detail_and_variant_id, array_agg(DISTINCT t.tag ORDER BY t.tag) AS tags
    FROM accounting_schema.inventory_item_tags t
    WHERE t.status = 'active' AND t.tag IS NOT NULL
    GROUP BY t.inventory_item_detail_and_variant_id
) tags_agg ON tags_agg.inventory_item_detail_and_variant_id = v.id

LEFT JOIN (
    SELECT bc.inventory_item_detail_and_variant_id, array_agg(DISTINCT bc.barcode ORDER BY bc.barcode) AS barcodes
    FROM accounting_schema.inventory_item_barcodes bc
    WHERE bc.status = 'active' AND bc.barcode IS NOT NULL
    GROUP BY bc.inventory_item_detail_and_variant_id
) barcodes_agg ON barcodes_agg.inventory_item_detail_and_variant_id = v.id

LEFT JOIN LATERAL (
    SELECT jsonb_agg(row_to_json(cf.*)) AS custom_fields
    FROM public.mv_inventory_item_custom_fields cf
    WHERE cf.inventory_item_id = i.id
) cf_agg ON true

WHERE i.status NOT IN ('DELETED', 'DRAFT', 'deleted', 'draft');

CREATE UNIQUE INDEX idx_mv_inventory_items_pk
ON public.mv_inventory_items(row_id);

CREATE INDEX idx_mv_inventory_items_item_id
ON public.mv_inventory_items(id);

CREATE INDEX idx_mv_inventory_items_tenant_workspace
ON public.mv_inventory_items(tenant_id, workspace_id);

CREATE INDEX idx_mv_inventory_items_item_name
ON public.mv_inventory_items(item_name);

CREATE INDEX idx_mv_inventory_items_sku
ON public.mv_inventory_items(sku);

CREATE INDEX idx_mv_inventory_items_item_type
ON public.mv_inventory_items(item_type);

CREATE INDEX idx_mv_inventory_items_item_category
ON public.mv_inventory_items(item_category);

CREATE INDEX idx_mv_inventory_items_is_variant
ON public.mv_inventory_items(is_variant);

CREATE INDEX idx_mv_inventory_items_location
ON public.mv_inventory_items(location_id);

CREATE INDEX idx_mv_inventory_items_created_at
ON public.mv_inventory_items(created_at);

CREATE INDEX idx_mv_inventory_items_tags_gin
ON public.mv_inventory_items USING gin (tags);

RESET ROLE;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO reporting_user;
