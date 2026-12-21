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
