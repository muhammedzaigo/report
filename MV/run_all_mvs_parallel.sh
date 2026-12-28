#!/usr/bin/env bash
# Rebuilds all foreign tables and all materialized views, running independent
# MV files in parallel. Equivalent to refresh_schemas.sql, but faster.
#
# Usage:   ./run_all_mvs_parallel.sh
# Config (env vars, all optional):
#   PSQL_OPTS  connection args   (default: "-h localhost -U postgres -d reporting_db")
#   PGPASSWORD password for that user (or use ~/.pgpass)
#   JOBS       parallel psql sessions (default: 8)
#
# Wave 1 = custom-field / aggregate MVs (depend only on foreign tables)
# Wave 2 = main MVs (depend on wave-1 MVs). Wave 2 starts only after wave 1 succeeds.
set -uo pipefail
cd "$(dirname "$0")"

PSQL_OPTS="${PSQL_OPTS:--h localhost -U postgres -d reporting_db}"
JOBS="${JOBS:-8}"
LOGDIR="$(mktemp -d)"

WAVE1=(
  User/User/custom_field.sql User/Company/custom_field.sql
  User/Contact/custom_field.sql User/Contact/company_custom_field.sql
  Job/Asset/custom_field.sql
  Job/Amc/custom_field.sql Job/Amc/amc_assets.sql Job/Amc/amc_services.sql
  Job/Job/custom_field.sql Job/Job/add_on_custom_field.sql Job/Job/amc_assets.sql
  Job/Job/amc_services.sql Job/Job/assets.sql Job/Job/checklist.sql
  Job/Job/cost_tracking.sql Job/Job/teams.sql Job/Job/technicians.sql
  Job/Job/time_tracking.sql
  Job/Lead/custom_field.sql Job/Lead/forms.sql
  Job/Task/custom_field.sql Job/Task/forms.sql
  Job/Deal/custom_field.sql Job/Deal/forms.sql
  Tracking/Visit/custom_field.sql Tracking/Trip/custom_field.sql Tracking/Attandence/custom_field.sql
  Accounting/Estimate/custom_field.sql Accounting/Estimate/custom_field_summary.sql
  Accounting/Estimate/custom_field_secondary.sql
  Accounting/Invoice/custom_field.sql Accounting/Invoice/custom_field_summary.sql
  Accounting/Invoice/custom_field_secondary.sql Accounting/Invoice/payments.sql
  Accounting/Inventory/custom_field.sql Accounting/Inventory/bundle_products.sql
)
WAVE2=(
  User/User/user.sql User/Company/company.sql User/Contact/contact.sql
  Job/Asset/asset.sql Job/Amc/amc.sql Job/Job/job.sql Job/Lead/lead.sql
  Job/Task/task.sql Job/Deal/deal.sql
  Tracking/Visit/visit.sql Tracking/Trip/trip.sql Tracking/Attandence/attandence.sql
  Accounting/Estimate/estimate.sql Accounting/Invoice/invoice.sql Accounting/Inventory/inventory.sql
)

run_wave() {
  local name="$1"; shift
  echo "== $name: ${#} files, up to $JOBS in parallel"
  printf '%s\n' "$@" | xargs -P "$JOBS" -I{} bash -c '
    f="{}"; log="'"$LOGDIR"'/$(echo "$f" | tr / _).log"
    if psql '"$PSQL_OPTS"' -X -q -v ON_ERROR_STOP=1 -f "$f" >"$log" 2>&1
    then echo "  ok    $f"; else echo "  FAIL  $f  (log: $log)"; exit 255; fi'
}

echo "== Refreshing foreign tables"
psql $PSQL_OPTS -X -v ON_ERROR_STOP=1 -f refresh_foreign_tables.sql || { echo "foreign table refresh failed"; exit 1; }

# Row counts are lost when foreign tables are re-imported; without them the joins can be very slow
echo "== Analyzing foreign tables"
psql $PSQL_OPTS -X -q -v ON_ERROR_STOP=1 -f analyze_foreign_tables.sql || { echo "analyze failed"; exit 1; }

run_wave "wave 1 (custom fields / aggregates)" "${WAVE1[@]}" || { echo "Wave 1 failed; logs in $LOGDIR"; exit 1; }
# lead.sql / deal.sql run `SET ROLE reporting_user`, so it must be able to read the wave-1 MVs
psql $PSQL_OPTS -X -q -v ON_ERROR_STOP=1 -c "GRANT SELECT ON ALL TABLES IN SCHEMA public TO reporting_user" || exit 1

run_wave "wave 2 (main views)" "${WAVE2[@]}" || { echo "Wave 2 failed; logs in $LOGDIR"; exit 1; }
echo "All materialized views created. Logs: $LOGDIR"
