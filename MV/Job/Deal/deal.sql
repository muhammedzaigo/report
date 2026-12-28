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