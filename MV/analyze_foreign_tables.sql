-- ============================================================================
-- Collect row counts for the foreign tables used by the report views.
--
-- Without this PostgreSQL guesses the table sizes and can pick very slow joins
-- when the views are created or refreshed. It never does this by itself for
-- foreign tables.
--
-- Run in reporting_db as postgres (the owner of the foreign tables):
--   * before create_modules.sql
--   * again every few weeks, or after a large data import
-- It only reads the source tables.
--
-- The list is every foreign table used in create_modules.sql. Add new ones here.
-- ============================================================================

RESET ROLE;

ANALYZE accounting_schema.estimate_customfield;
ANALYZE accounting_schema.estimate_customfield_option;
ANALYZE accounting_schema.estimate_customfield_value;
ANALYZE accounting_schema.estimate_defaultfield_option;
ANALYZE accounting_schema.estimate_secondary_customfield;
ANALYZE accounting_schema.estimate_secondary_customfield_option;
ANALYZE accounting_schema.estimate_secondary_customfield_value;
ANALYZE accounting_schema.estimate_summary_customfield;
ANALYZE accounting_schema.estimate_summary_customfield_option;
ANALYZE accounting_schema.estimate_summary_customfield_value;
ANALYZE accounting_schema.estimate_terms_and_condition_settings;
ANALYZE accounting_schema.estimates;
ANALYZE accounting_schema.inventory_item_barcodes;
ANALYZE accounting_schema.inventory_item_bundle_products;
ANALYZE accounting_schema.inventory_item_customfield;
ANALYZE accounting_schema.inventory_item_customfield_option;
ANALYZE accounting_schema.inventory_item_customfield_value;
ANALYZE accounting_schema.inventory_item_detail_and_variants;
ANALYZE accounting_schema.inventory_item_tags;
ANALYZE accounting_schema.inventory_items;
ANALYZE accounting_schema.invoice_customfield;
ANALYZE accounting_schema.invoice_customfield_option;
ANALYZE accounting_schema.invoice_customfield_value;
ANALYZE accounting_schema.invoice_defaultfield_option;
ANALYZE accounting_schema.invoice_payments;
ANALYZE accounting_schema.invoice_secondary_customfield;
ANALYZE accounting_schema.invoice_secondary_customfield_option;
ANALYZE accounting_schema.invoice_secondary_customfield_value;
ANALYZE accounting_schema.invoice_summary_customfield;
ANALYZE accounting_schema.invoice_summary_customfield_option;
ANALYZE accounting_schema.invoice_summary_customfield_value;
ANALYZE accounting_schema.invoice_terms_and_condition_settings;
ANALYZE accounting_schema.invoices;
ANALYZE accounting_schema.payment_methods;
ANALYZE job_schema.amc_customfield;
ANALYZE job_schema.amc_customfield_option;
ANALYZE job_schema.amc_customfield_value;
ANALYZE job_schema.amc_types;
ANALYZE job_schema.amcs;
ANALYZE job_schema.asset_customfield;
ANALYZE job_schema.asset_customfield_option;
ANALYZE job_schema.asset_customfield_value;
ANALYZE job_schema.asset_defaultfield_option;
ANALYZE job_schema.assets;
ANALYZE job_schema.assign_checklists;
ANALYZE job_schema.checklist_settings;
ANALYZE job_schema.deal_customfield;
ANALYZE job_schema.deal_customfield_option;
ANALYZE job_schema.deal_customfield_value;
ANALYZE job_schema.deal_defaultfield_option;
ANALYZE job_schema.deal_settings_pipeline_stages;
ANALYZE job_schema.deal_settings_pipelines;
ANALYZE job_schema.deal_tags;
ANALYZE job_schema.deals;
ANALYZE job_schema.followups;
ANALYZE job_schema.job_add_costs;
ANALYZE job_schema.job_add_on_customfield;
ANALYZE job_schema.job_add_on_customfield_option;
ANALYZE job_schema.job_add_on_customfield_value;
ANALYZE job_schema.job_add_times;
ANALYZE job_schema.job_amc_or_assets;
ANALYZE job_schema.job_assigned_teams;
ANALYZE job_schema.job_assigned_technicians;
ANALYZE job_schema.job_cost_tracking_settings;
ANALYZE job_schema.job_customfield;
ANALYZE job_schema.job_customfield_option;
ANALYZE job_schema.job_customfield_value;
ANALYZE job_schema.job_defaultfield_option;
ANALYZE job_schema.job_revisits;
ANALYZE job_schema.job_tags;
ANALYZE job_schema.job_time_tracking_settings;
ANALYZE job_schema.jobs;
ANALYZE job_schema.lead_customfield;
ANALYZE job_schema.lead_customfield_option;
ANALYZE job_schema.lead_customfield_value;
ANALYZE job_schema.lead_defaultfield_option;
ANALYZE job_schema.lead_settings_pipeline_stages;
ANALYZE job_schema.lead_settings_pipelines;
ANALYZE job_schema.lead_tags;
ANALYZE job_schema.leads;
ANALYZE job_schema.task_customfield;
ANALYZE job_schema.task_customfield_option;
ANALYZE job_schema.task_customfield_value;
ANALYZE job_schema.task_defaultfield_option;
ANALYZE tracking_schema.attendance_customfield;
ANALYZE tracking_schema.attendance_customfield_option;
ANALYZE tracking_schema.attendance_customfield_value;
ANALYZE tracking_schema.attendances;
ANALYZE tracking_schema.trip_customfield;
ANALYZE tracking_schema.trip_customfield_option;
ANALYZE tracking_schema.trip_customfield_value;
ANALYZE tracking_schema.trips;
ANALYZE tracking_schema.visit_customfield;
ANALYZE tracking_schema.visit_customfield_option;
ANALYZE tracking_schema.visit_customfield_value;
ANALYZE tracking_schema.visits;
ANALYZE user_schema.account_types;
ANALYZE user_schema.companies;
ANALYZE user_schema.company_associate_users;
ANALYZE user_schema.company_contact_customfield;
ANALYZE user_schema.company_contact_customfield_option;
ANALYZE user_schema.company_contact_customfield_value;
ANALYZE user_schema.company_customfield;
ANALYZE user_schema.company_customfield_option;
ANALYZE user_schema.company_customfield_value;
ANALYZE user_schema.company_locations;
ANALYZE user_schema.company_phone_no;
ANALYZE user_schema.company_tags;
ANALYZE user_schema.contact_associate_users;
ANALYZE user_schema.contact_customfield;
ANALYZE user_schema.contact_customfield_option;
ANALYZE user_schema.contact_customfield_value;
ANALYZE user_schema.contact_locations;
ANALYZE user_schema.contact_phone_no;
ANALYZE user_schema.contact_tags;
ANALYZE user_schema.contacts;
ANALYZE user_schema.locations;
ANALYZE user_schema.teams;
ANALYZE user_schema.user_customfield;
ANALYZE user_schema.user_customfield_option;
ANALYZE user_schema.user_customfield_value;
ANALYZE user_schema.user_location_association;
ANALYZE user_schema.user_tags;
ANALYZE user_schema.user_team_association;
ANALYZE user_schema.user_workspace_association;
ANALYZE user_schema.users;
ANALYZE user_schema.workspaces;
