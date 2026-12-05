-- FF360 F8: private, non-posting GL opening-import preview.
-- Does not create accounts, approve a balance, store input, create a journal or enable a gate.
-- The preview is not an approval; real source documents, ledger reconciliation, UI and signed-in acceptance remain separate.
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_opening_import_preview(p jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path TO ''
AS $fn$
DECLARE
 issues text[]:=ARRAY[]::text[]; blockers text[]:=ARRAY[]::text[];
 line jsonb; code text; codes text[]:=ARRAY[]::text[]; dr numeric:=0; cr numeric:=0;
 d numeric; c numeric; branch_key uuid; day_key date; n integer:=0; missing_accounts integer:=0;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR octet_length(p::text)>100000
 OR p-ARRAY['branch_code','business_date','manual_ref','evidence_ref','lines']<>'{}'::jsonb
 OR jsonb_typeof(p->'branch_code') IS DISTINCT FROM 'string'
 OR jsonb_typeof(p->'business_date') IS DISTINCT FROM 'string'
 OR jsonb_typeof(p->'manual_ref') IS DISTINCT FROM 'string'
 OR jsonb_typeof(p->'evidence_ref') IS DISTINCT FROM 'string'
 OR jsonb_typeof(p->'lines') IS DISTINCT FROM 'array' THEN
  RETURN jsonb_build_object('status','invalid','issues',jsonb_build_array('invalid_envelope'),'posting_allowed',false);
 END IF;
 n:=jsonb_array_length(p->'lines');
 IF n NOT BETWEEN 2 AND 100 THEN
  RETURN jsonb_build_object('status','invalid','issues',jsonb_build_array('invalid_line_count'),'posting_allowed',false);
 END IF;
 IF p->>'business_date' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' THEN issues:=array_append(issues,'invalid_business_date');
 ELSE
  BEGIN
   day_key:=(p->>'business_date')::date;
   IF day_key<date '2020-01-01' OR day_key>public.ff_business_date(now()) THEN issues:=array_append(issues,'invalid_business_date'); END IF;
  EXCEPTION WHEN datetime_field_overflow OR invalid_datetime_format THEN issues:=array_append(issues,'invalid_business_date'); END;
 END IF;
 IF length(btrim(p->>'manual_ref')) NOT BETWEEN 1 AND 160 OR btrim(p->>'manual_ref') IS DISTINCT FROM p->>'manual_ref' THEN issues:=array_append(issues,'invalid_manual_ref'); END IF;
 IF length(btrim(p->>'evidence_ref')) NOT BETWEEN 5 AND 300 THEN issues:=array_append(issues,'missing_evidence_reference'); END IF;
 SELECT b.id INTO branch_key FROM public.ff_branches b WHERE b.code=p->>'branch_code' AND b.active AND b.code IN ('cairo','sam_mall','khamseen');
 IF branch_key IS NULL THEN issues:=array_append(issues,'unknown_operating_branch'); END IF;
 FOR line IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
  IF jsonb_typeof(line) IS DISTINCT FROM 'object' OR line-ARRAY['account_code','debit','credit']<>'{}'::jsonb
  OR jsonb_typeof(line->'account_code') IS DISTINCT FROM 'string' OR line->>'account_code' !~ '^[A-Z0-9][A-Z0-9._-]{1,39}$'
  OR jsonb_typeof(line->'debit') IS DISTINCT FROM 'number' OR jsonb_typeof(line->'credit') IS DISTINCT FROM 'number' THEN
   issues:=array_append(issues,'invalid_line_shape'); CONTINUE;
  END IF;
  code:=line->>'account_code';
  IF code=ANY(codes) THEN issues:=array_append(issues,'duplicate_account_code'); ELSE codes:=array_append(codes,code); END IF;
  d:=(line->>'debit')::numeric;c:=(line->>'credit')::numeric;
  IF d NOT BETWEEN 0 AND 100000000000 OR c NOT BETWEEN 0 AND 100000000000 OR d<>round(d,2) OR c<>round(c,2)
  OR NOT ((d>0 AND c=0) OR (c>0 AND d=0)) THEN
   issues:=array_append(issues,'invalid_line_amount'); CONTINUE;
  END IF;
  dr:=dr+d; cr:=cr+c;
 END LOOP;
 IF dr<=0 OR dr<>cr THEN issues:=array_append(issues,'unbalanced_journal'); END IF;
 IF cardinality(issues)>0 THEN
  RETURN jsonb_build_object('status','invalid','issues',to_jsonb(issues),'posting_allowed',false);
 END IF;
 SELECT count(*)::int INTO missing_accounts FROM unnest(codes) x(code_value)
 WHERE NOT EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts a WHERE a.code=x.code_value AND a.active);
 IF missing_accounts>0 THEN blockers:=array_append(blockers,'approved_active_accounts_missing'); END IF;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries j WHERE j.branch_id=branch_key AND j.manual_ref=p->>'manual_ref') THEN blockers:=array_append(blockers,'manual_reference_already_used'); END IF;
 RETURN jsonb_build_object('status',CASE WHEN cardinality(blockers)>0 THEN 'blocked' ELSE 'ready_for_review' END,
 'issues',to_jsonb(blockers),'line_count',n,'missing_accounts',missing_accounts,'debit_total',dr,'credit_total',cr,'posting_allowed',false,'requires_approval',true);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_gl_opening_import_preview(jsonb) FROM PUBLIC, anon, authenticated, service_role;
DO $verify$
BEGIN
 IF has_function_privilege('anon','ff_private.ff360_gl_opening_import_preview(jsonb)','EXECUTE')
 OR has_function_privilege('authenticated','ff_private.ff360_gl_opening_import_preview(jsonb)','EXECUTE')
 OR has_function_privilege('service_role','ff_private.ff360_gl_opening_import_preview(jsonb)','EXECUTE') THEN RAISE EXCEPTION 'private preview exposed'; END IF;
END $verify$;
