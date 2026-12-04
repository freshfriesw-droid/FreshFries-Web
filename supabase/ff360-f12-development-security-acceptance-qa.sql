-- Fresh Fries 360 F12 development-only database acceptance guard.
-- Run as the existing database administrator. Read-only: no test transactions,
-- no role changes, no activation, no customer/staff records in output.
-- PASS covers only the explicit invariants below, not commercial readiness.
DO $qa$
DECLARE
  n_tables integer; n_relations integer; n_functions integer;
  bad_rls integer; bad_acl integer; bad_function_acl integer; bad_schema_acl integer;
  branches integer; branch_codes integer; bad_gates integer;
BEGIN
  SELECT count(*), count(*) FILTER (WHERE NOT c.relrowsecurity)
    INTO n_tables,bad_rls FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='ff_private' AND c.relname LIKE 'ff360%'
      AND c.relkind IN ('r','p');
  SELECT count(*) INTO n_relations FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='ff_private' AND c.relname LIKE 'ff360%'
      AND c.relkind IN ('r','p','v','m','S');
  SELECT count(*) INTO n_functions FROM pg_catalog.pg_proc f
    JOIN pg_catalog.pg_namespace n ON n.oid=f.pronamespace
    WHERE n.nspname='ff_private' AND f.proname LIKE 'ff360%';
  IF n_tables<48 OR n_relations<n_tables OR n_functions=0 OR bad_rls<>0
    THEN RAISE EXCEPTION 'F12 private relation/RLS acceptance failed'; END IF;
  SELECT count(*) INTO bad_schema_acl FROM pg_catalog.pg_roles r
    WHERE r.rolname IN ('anon','authenticated','service_role')
      AND (has_schema_privilege(r.rolname,'ff_private','USAGE')
        OR has_schema_privilege(r.rolname,'ff_private','CREATE'));
  IF (SELECT count(*) FROM pg_catalog.pg_roles WHERE rolname IN ('anon','authenticated','service_role'))<>3
    OR bad_schema_acl<>0 THEN RAISE EXCEPTION 'F12 private schema ACL acceptance failed'; END IF;
  SELECT count(*) INTO bad_acl FROM pg_catalog.pg_roles r
    CROSS JOIN pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
    WHERE r.rolname IN ('anon','authenticated','service_role')
      AND n.nspname='ff_private' AND c.relname LIKE 'ff360%'
      AND CASE WHEN c.relkind IN ('r','p','v','m') THEN
        has_table_privilege(r.rolname,c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
        OR has_any_column_privilege(r.rolname,c.oid,'SELECT,INSERT,UPDATE,REFERENCES')
      WHEN c.relkind='S' THEN has_sequence_privilege(r.rolname,c.oid,'USAGE,SELECT,UPDATE')
      ELSE false END;
  SELECT count(*) INTO bad_function_acl FROM pg_catalog.pg_roles r
    CROSS JOIN pg_catalog.pg_proc f JOIN pg_catalog.pg_namespace n ON n.oid=f.pronamespace
    WHERE r.rolname IN ('anon','authenticated','service_role')
      AND n.nspname='ff_private' AND f.proname LIKE 'ff360%'
      AND has_function_privilege(r.rolname,f.oid,'EXECUTE');
  IF bad_acl<>0 OR bad_function_acl<>0 THEN RAISE EXCEPTION 'F12 private direct grant acceptance failed'; END IF;
  SELECT count(*),count(DISTINCT code) INTO branches,branch_codes FROM public.ff_branches
    WHERE active AND code IN ('cairo','sam_mall','khamseen');
  IF branches<>3 OR branch_codes<>3 THEN RAISE EXCEPTION 'F12 approved branch registry acceptance failed'; END IF;
  SELECT count(*) FILTER (WHERE flag IS DISTINCT FROM false) INTO bad_gates FROM
    (VALUES ((SELECT enabled FROM ff_private.ff360_financial_dev_gate WHERE singleton)),
            ((SELECT enabled FROM ff_private.ff360_gl_dev_gate WHERE singleton)),
            ((SELECT enabled FROM ff_private.ff360_inventory_dev_gate WHERE singleton))) g(flag);
  IF bad_gates<>0 THEN RAISE EXCEPTION 'F12 development gate acceptance failed'; END IF;
  IF EXISTS (SELECT 1 FROM ff_private.ff360_inventory_reconciliation WHERE NOT consistent)
    THEN RAISE EXCEPTION 'F12 inventory reconciliation drift'; END IF;
END $qa$;
SELECT 'PASS: scoped F12 development security and gate guard' AS result,
 (SELECT count(*) FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='ff_private' AND c.relname LIKE 'ff360%' AND c.relkind IN ('r','p')) AS protected_tables,
 (SELECT count(*) FROM pg_catalog.pg_proc f JOIN pg_catalog.pg_namespace n ON n.oid=f.pronamespace
  WHERE n.nspname='ff_private' AND f.proname LIKE 'ff360%') AS private_functions,
 (SELECT count(*) FROM ff_private.ff360_gl_entries) AS journal_entries,
 (SELECT count(*) FROM ff_private.ff360_inventory_movements) AS stock_movements,
 (SELECT count(*) FROM ff_private.ff360_purchase_receipts) AS purchase_receipts,
 (SELECT count(*) FROM ff_private.ff360_purchase_supplier_refs WHERE verified) AS verified_suppliers,
 (SELECT count(*) FROM ff_private.ff360_purchase_supplier_refs) AS supplier_refs,
 (SELECT pending FROM ff_private.ff360_hr_identity_review_status) AS pending_identity_reviews,
 (SELECT last_status FROM ff_private.ff360_menu_sync_state WHERE singleton) AS menu_sync_status;
