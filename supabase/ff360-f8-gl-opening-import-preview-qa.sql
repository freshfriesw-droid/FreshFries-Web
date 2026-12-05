-- Opening GL import preview: structural/financial negative fixtures; no posted amounts.
-- A balanced valid envelope with nonexistent chart codes MUST stay blocked.
DO $qa$
DECLARE p jsonb; result jsonb; r record; test_count int:=0; code1 text:='QA-A-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)); code2 text:='QA-B-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,12)); before_count bigint; after_count bigint;
BEGIN
 SELECT count(*) INTO before_count FROM ff_private.ff360_gl_entries;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts WHERE code IN (code1,code2)) THEN RAISE EXCEPTION 'synthetic code collision'; END IF;
 p:=jsonb_build_object('branch_code','cairo','business_date',public.ff_business_date(now())::text,'manual_ref','QA-'||gen_random_uuid()::text,'evidence_ref','synthetic fixture only','lines',jsonb_build_array(jsonb_build_object('account_code',code1,'debit',100,'credit',0),jsonb_build_object('account_code',code2,'debit',0,'credit',100)));
 FOR r IN SELECT * FROM (VALUES
 ('balanced-but-no-approved-accounts',p,'blocked','approved_active_accounts_missing'),
 ('unbalanced',jsonb_set(p,'{lines,1,credit}','99'),'invalid','unbalanced_journal'),
 ('duplicate-account',jsonb_set(p,'{lines,1,account_code}',to_jsonb(code1)),'invalid','duplicate_account_code'),
 ('negative',jsonb_set(p,'{lines,0,debit}','-1'),'invalid','invalid_line_amount'),
 ('mixed-debit-credit',jsonb_set(p,'{lines,0,credit}','1'),'invalid','invalid_line_amount'),
 ('fraction-beyond-precision',jsonb_set(p,'{lines,0,debit}','100.001'),'invalid','invalid_line_amount'),
 ('numeric-string',jsonb_set(p,'{lines,0,debit}','"100"'),'invalid','invalid_line_shape'),
 ('zero-only-line',jsonb_set(p,'{lines,0,debit}','0'),'invalid','invalid_line_amount'),
 ('extra-private-field',p||'{"supplier_private":"fixture"}'::jsonb,'invalid','invalid_envelope'),
 ('missing-evidence',jsonb_set(p,'{evidence_ref}','""'),'invalid','missing_evidence_reference'),
 ('unknown-branch',jsonb_set(p,'{branch_code}','"QA-invalid"'),'invalid','unknown_operating_branch'),
 ('invalid-date',jsonb_set(p,'{business_date}','"2026-02-31"'),'invalid','invalid_business_date'),
 ('empty-lines',jsonb_set(p,'{lines}','[]'),'invalid','invalid_line_count'),
 ('extra-line-field',jsonb_set(p,'{lines,0}',(p#>'{lines,0}')||'{"comment":"fixture"}'::jsonb),'invalid','invalid_line_shape')
 ) x(test_name,fixture,expected_status,expected_issue)
 LOOP
  result:=ff_private.ff360_gl_opening_import_preview(r.fixture);
  IF result->>'status' IS DISTINCT FROM r.expected_status OR NOT coalesce((result->'issues')?r.expected_issue,false) OR result->'posting_allowed' IS DISTINCT FROM 'false'::jsonb THEN RAISE EXCEPTION 'FAIL %: %',r.test_name,result; END IF;
  IF r.expected_status='blocked' AND (result->>'missing_accounts')::int<>2 THEN RAISE EXCEPTION 'unexpected missing account count'; END IF;
  test_count:=test_count+1;
 END LOOP;
 SELECT count(*) INTO after_count FROM ff_private.ff360_gl_entries;
 IF test_count<>14 OR before_count<>after_count OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'unexpected mutation or test count'; END IF;
END $qa$;
SELECT 'PASS' result,14 fixture_checks,(SELECT count(*) FROM ff_private.ff360_gl_entries) journal_entries,(SELECT count(*) FROM ff_private.ff360_gl_accounts) accounts,(SELECT enabled FROM ff_private.ff360_gl_dev_gate) gl_gate;
