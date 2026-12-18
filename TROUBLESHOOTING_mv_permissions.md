# Fix: `permission denied for materialized view mv_*`

Run in `reporting_db` as `postgres` (superuser).

```sql
-- 1. confirm
SELECT matviewname, matviewowner FROM pg_matviews WHERE schemaname='public' ORDER BY 2,1;

-- 2. make reporting_user own every MV (fixes both reads and REFRESH)
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT matviewname FROM pg_matviews
           WHERE schemaname='public' AND matviewowner <> 'reporting_user' LOOP
    EXECUTE format('ALTER MATERIALIZED VIEW public.%I OWNER TO reporting_user', r.matviewname);
  END LOOP;
END $$;
```

Run step 1 again afterwards; every row should show `reporting_user`.
