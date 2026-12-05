-- FF360 GL preview: positive fixtures in a rolled-back subtransaction only.
-- No real account approval, journal, posting, or gate change.
DO $qa$
DECLARE before_accounts bigint; before_journals bigint; code_a text:='QA-A-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)); code_b text:='QA-B-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)); p jsonb; r jsonb; b text; passed int:=0;
BEGIN
 SELECT count(*) INTO before_accounts FROM ff_private.ff360_gl_accounts;
 SELECT count(*) INTO before_journals FROM ff_private.ff360_gl_entries;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'requires closed GL gate'; END IF;
 BEGIN
  INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,active,approval_ref) VALUES
  (code_a,'SYNTHETIC QA ONLY','asset',true,'QA FIXTURE ONLY - rollback'),
  (code_b,'SYNTHETIC QA ONLY','equity',true,'QA FIXTURE ONLY - rollback');
  FOREACH b IN ARRAY ARRAY['cairo','sam_mall','khamseen'] LOOP
   p:=jsonb_build_object('branch_code',b,'business_date',public.ff_business_date(now())::text,'manual_ref','QA-'||gen_random_uuid()::text,'evidence_ref','synthetic rollback fixture','lines',jsonb_build_array(jsonb_build_object('account_code',code_a,'debit',100.25,'credit',0),jsonb_build_object('account_code',code_b,'debit',0,'credit',100.25)));
   r:=ff_private.ff360_gl_opening_import_preview(p);
   IF r->>'status' IS DISTINCT FROM 'ready_for_review' OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb OR r->'requires_approval' IS DISTINCT FROM 'true'::jsonb OR (r->>'debit_total')::numeric IS DISTINCT FROM 100.25 OR (r->>'credit_total')::numeric IS DISTINCT FROM 100.25 OR (r->>'missing_accounts')::int IS DISTINCT FROM 0 THEN RAISE EXCEPTION 'balanced fixture failed for %',b; END IF;
   passed:=passed+1;
  END LOOP;
  UPDATE ff_private.ff360_gl_accounts SET active=false WHERE code=code_b;
  r:=ff_private.ff360_gl_opening_import_preview(p);
  IF r->>'status' IS DISTINCT FROM 'blocked' OR (r->>'missing_accounts')::int IS DISTINCT FROM 1 OR NOT coalesce((r->'issues')?'approved_active_accounts_missing',false) OR r->'posting_allowed' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'inactive account fixture failed'; END IF;
  passed:=passed+1;
  RAISE EXCEPTION USING ERRCODE='PZ001',MESSAGE='intentional rollback of synthetic fixtures';
 EXCEPTION WHEN SQLSTATE 'PZ001' THEN
  IF SQLERRM IS DISTINCT FROM 'intentional rollback of synthetic fixtures' OR passed<>4 THEN RAISE EXCEPTION 'unexpected rollback marker'; END IF;
 END;
 IF (SELECT count(*) FROM ff_private.ff360_gl_accounts)<>before_accounts OR (SELECT count(*) FROM ff_private.ff360_gl_entries)<>before_journals OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts WHERE code IN (code_a,code_b)) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue or gate change'; END IF;
END $qa$;
SELECT 'PASS' result,4 fixture_checks,(SELECT count(*) FROM ff_private.ff360_gl_accounts) accounts,(SELECT count(*) FROM ff_private.ff360_gl_entries) journals,(SELECT enabled FROM ff_private.ff360_gl_dev_gate) gl_gate;
