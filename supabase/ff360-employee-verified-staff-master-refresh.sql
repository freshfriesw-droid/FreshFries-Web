-- Refresh identity fields only for previously corroborated staff bindings.
BEGIN;
CREATE FUNCTION ff_private.ff360_employee_refresh_verified_staff() RETURNS integer LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE n int;
BEGIN
 WITH eligible AS (
 SELECT s.id,e.master_data->>'name' AS name,btrim(e.master_data->>'phone') AS phone
 FROM ff_private.ff360_hr_identity_candidates c JOIN ff_private.ff360_employee_master_refs e ON e.employee_code=c.employee_code
 JOIN public.ff_staff s ON s.id=c.staff_id JOIN public.ff_branches b ON b.id=s.branch_id
 WHERE c.state='verified' AND e.source_present AND s.active
 AND b.code=CASE e.master_data->>'branch' WHEN 'القاهرة' THEN 'cairo' WHEN 'سام مول' THEN 'sam_mall' WHEN 'الخمسين' THEN 'khamseen' END
 AND length(btrim(e.master_data->>'name')) BETWEEN 1 AND 300
 AND btrim(e.master_data->>'phone') ~ '^[+0-9 ()-]{7,25}$'
 AND length(regexp_replace(e.master_data->>'phone','[^0-9]','','g')) BETWEEN 9 AND 15
 AND (SELECT count(*) FROM ff_private.ff360_employee_master_refs x WHERE x.source_present AND right(regexp_replace(coalesce(x.master_data->>'phone',''),'[^0-9]','','g'),9)=right(regexp_replace(e.master_data->>'phone','[^0-9]','','g'),9))=1
 AND NOT EXISTS(SELECT 1 FROM public.ff_staff x WHERE x.id<>s.id AND x.active AND right(regexp_replace(coalesce(x.phone,''),'[^0-9]','','g'),9)=right(regexp_replace(e.master_data->>'phone','[^0-9]','','g'),9))
 AND (SELECT count(*) FROM ff_private.ff360_hr_identity_candidates x WHERE x.staff_id=s.id AND x.state='verified')=1
 )
 UPDATE public.ff_staff s SET name=x.name,phone=x.phone,updated_at=clock_timestamp() FROM eligible x WHERE s.id=x.id AND ROW(s.name,s.phone) IS DISTINCT FROM ROW(x.name,x.phone);
 GET DIAGNOSTICS n=ROW_COUNT;RETURN n;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_employee_refresh_verified_staff() FROM PUBLIC,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION ff_private.ff360_employee_accept_snapshot(p jsonb, p_revision bigint)
 RETURNS integer
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE st ff_private.ff360_employee_sync_state%ROWTYPE; j jsonb;r jsonb;n int;h text;code text;md jsonb;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR p->>'schema_version' IS DISTINCT FROM '1' OR jsonb_typeof(p->'rows') IS DISTINCT FROM 'array' OR p_revision IS NULL OR p_revision<1 OR octet_length(p::text)>1000000 THEN RAISE EXCEPTION 'invalid employee snapshot' USING ERRCODE='22023';END IF;
 r:=p->'rows';h:=p->>'hash';n:=jsonb_array_length(r);
 IF n>5000 OR h IS DISTINCT FROM encode(extensions.digest(r::text,'sha256'),'hex') OR (SELECT count(DISTINCT x->>'employee_code') FROM jsonb_array_elements(r) a(x))<>n THEN RAISE EXCEPTION 'employee source digest or identity invalid' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT st FROM ff_private.ff360_employee_sync_state WHERE singleton FOR UPDATE;
 IF p_revision<st.revision OR (p_revision=st.revision AND h IS DISTINCT FROM st.snapshot_hash) THEN RAISE EXCEPTION 'stale or conflicting employee revision' USING ERRCODE='22023';END IF;
 IF p_revision=st.revision THEN UPDATE ff_private.ff360_employee_sync_state SET last_success_at=clock_timestamp() WHERE singleton;RETURN n;END IF;
 FOR j IN SELECT x FROM jsonb_array_elements(r) a(x) LOOP
  code:=j->>'employee_code';md:=j->'master';
  IF code IS NULL OR code !~ '^FF-EMP-[0-9]{4}$' OR jsonb_typeof(md) IS DISTINCT FROM 'object' OR coalesce(length(btrim(md->>'name')),0) NOT BETWEEN 1 AND 300 OR NOT (md ?& ARRAY['name','branch','duties','phone','regular_hours','weekly_rest','data_source','schedule_source']) OR (md-ARRAY['name','branch','duties','phone','regular_hours','weekly_rest','data_source','schedule_source'])<>'{}'::jsonb OR coalesce(jsonb_typeof(j->'salary_reference'),'missing') NOT IN ('object','null') THEN RAISE EXCEPTION 'employee field contract invalid' USING ERRCODE='22023';END IF;
  INSERT INTO ff_private.ff360_employee_master_refs(employee_code,master_data,salary_reference,source_revision,source_present)
  VALUES(code,md,nullif(j->'salary_reference','null'::jsonb),p_revision,true)
  ON CONFLICT(employee_code) DO UPDATE SET master_data=EXCLUDED.master_data,salary_reference=EXCLUDED.salary_reference,source_revision=p_revision,source_present=true,synced_at=clock_timestamp();
 END LOOP;
 UPDATE ff_private.ff360_employee_master_refs e SET source_present=false,source_revision=p_revision,synced_at=clock_timestamp() WHERE NOT EXISTS(SELECT 1 FROM jsonb_array_elements(r) a(x) WHERE x->>'employee_code'=e.employee_code);
 PERFORM ff_private.ff360_employee_refresh_verified_staff();
 UPDATE ff_private.ff360_employee_sync_state SET revision=p_revision,snapshot_hash=h,last_success_at=clock_timestamp(),row_count=n WHERE singleton;
 RETURN n;
END $function$
;
DO $qa$
DECLARE c text;k uuid;old public.ff_staff%ROWTYPE;afterrow public.ff_staff%ROWTYPE;changed integer;
BEGIN
 SELECT x.employee_code,x.staff_id INTO STRICT c,k FROM ff_private.ff360_hr_identity_candidates x JOIN public.ff_staff s ON s.id=x.staff_id WHERE x.state='verified' AND s.active ORDER BY x.employee_code LIMIT 1;
 SELECT * INTO STRICT old FROM public.ff_staff WHERE id=k;
 BEGIN
 UPDATE ff_private.ff360_employee_master_refs SET master_data=jsonb_set(master_data,'{name}',to_jsonb('QA temporary identity name'::text)) WHERE employee_code=c;
 changed:=ff_private.ff360_employee_refresh_verified_staff();
 SELECT * INTO STRICT afterrow FROM public.ff_staff WHERE id=k;
 IF changed<>1 OR afterrow.name<>'QA temporary identity name' OR ROW(afterrow.role,afterrow.branch_id,afterrow.active,afterrow.shift) IS DISTINCT FROM ROW(old.role,old.branch_id,old.active,old.shift) THEN RAISE EXCEPTION 'verified identity refresh mismatch';END IF;
 UPDATE ff_private.ff360_employee_master_refs SET master_data=jsonb_set(jsonb_set(master_data,'{branch}',to_jsonb('QA unrelated branch'::text)),'{name}',to_jsonb('QA rejected name'::text)) WHERE employee_code=c;
 PERFORM ff_private.ff360_employee_refresh_verified_staff();
 IF (SELECT name FROM public.ff_staff WHERE id=k)<>'QA temporary identity name' THEN RAISE EXCEPTION 'branch conflict changed identity';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback identity refresh QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF (SELECT name FROM public.ff_staff WHERE id=k) IS DISTINCT FROM old.name THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;