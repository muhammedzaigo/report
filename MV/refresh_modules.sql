-- Module-specific materialized view refresh. Paste into pgAdmin Query Tool and run.
-- Mirrors MODULE_VIEWS in backend-job-app/app/services/report/refresh.py.
--
-- Usage: edit the `modules` array below, then run the whole script.
--   Valid: 'User','Contact','Company','Job','Asset','AMC','Lead','Deal','Task',
--          'Estimate','Invoice','Attendance','Visit','Trip','Parts and service'
--   Use ARRAY['All'] to refresh everything.
-- Views are refreshed in dependency order; a view shared by modules runs once.
-- Missing views are skipped with a NOTICE; a failing view stops the script.

DO $$
DECLARE
    modules text[] := ARRAY['Job'];   -- <<< EDIT THIS

    map jsonb := '{
      "User":    ["mv_user_custom_fields","mv_users"],
      "Contact": ["mv_contact_custom_fields","mv_company_contact_custom_fields","mv_contacts"],
      "Company": ["mv_company_custom_fields","mv_companies"],
      "Job":     ["mv_job_custom_fields","mv_job_add_on_custom_fields","mv_job_amc_assets_agg",
                  "mv_job_amc_services_agg","mv_job_assets_agg","mv_job_checklists_agg",
                  "mv_job_cost_tracking_agg","mv_job_teams_agg","mv_job_technicians_agg",
                  "mv_job_time_tracking_agg","mv_jobs"],
      "Asset":   ["mv_asset_custom_fields","mv_assets"],
      "AMC":     ["mv_amc_custom_fields","mv_amc_assets_agg","mv_amc_services_agg","mv_amcs"],
      "Lead":    ["mv_job_custom_fields","mv_lead_custom_fields","mv_lead_forms_agg","mv_leads"],
      "Deal":    ["mv_deal_custom_fields","mv_deal_forms_agg","mv_deals"],
      "Task":    ["mv_job_technicians_agg","mv_task_custom_fields","mv_task_forms_agg","mv_tasks"],
      "Estimate":["mv_estimate_custom_fields","mv_estimate_secondary_custom_fields",
                  "mv_estimate_summary_custom_fields","mv_estimates"],
      "Invoice": ["mv_invoice_custom_fields","mv_invoice_secondary_custom_fields",
                  "mv_invoice_summary_custom_fields","mv_invoice_payments_agg","mv_invoices"],
      "Attendance": ["mv_attendance_custom_fields","mv_attendances"],
      "Visit":   ["mv_visit_custom_fields","mv_visits"],
      "Trip":    ["mv_trip_custom_fields","mv_trips"],
      "Parts and service": ["mv_inventory_item_custom_fields","mv_inventory_item_bundle_products_agg",
                            "mv_inventory_items"]
    }'::jsonb;

    m text;
    v text;
    done text[] := '{}';
    t0 timestamptz;
BEGIN
    IF 'All' = ANY(modules) THEN
        SELECT array_agg(k) INTO modules FROM jsonb_object_keys(map) AS k;
    END IF;

    FOREACH m IN ARRAY modules LOOP
        IF NOT map ? m THEN
            RAISE EXCEPTION 'Unknown module: %', m;
        END IF;
        FOR v IN SELECT jsonb_array_elements_text(map -> m) LOOP
            CONTINUE WHEN v = ANY(done);
            done := done || v;
            IF NOT EXISTS (SELECT 1 FROM pg_matviews
                           WHERE schemaname = 'public' AND matviewname = v) THEN
                RAISE NOTICE '[%] % skipped: view does not exist', m, v;
                CONTINUE;
            END IF;
            t0 := clock_timestamp();
            EXECUTE format('REFRESH MATERIALIZED VIEW public.%I', v);
            RAISE NOTICE '[%] % refreshed in %', m, v, clock_timestamp() - t0;
        END LOOP;
    END LOOP;
END
$$;
