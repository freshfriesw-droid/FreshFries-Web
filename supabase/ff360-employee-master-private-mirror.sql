BEGIN;
CREATE TABLE ff_private.ff360_employee_master_refs(
 employee_code text PRIMARY KEY CHECK(employee_code ~ '^FF-EMP-[0-9]{4}$'),master_data jsonb NOT NULL CHECK(jsonb_typeof(master_data)='object'),
 salary_reference jsonb CHECK(salary_reference IS NULL OR jsonb_typeof(salary_reference)='object'),source_revision bigint NOT NULL CHECK(source_revision>0),source_present boolean NOT NULL DEFAULT true,synced_at timestamptz NOT NULL DEFAULT clock_timestamp());
CREATE TABLE ff_private.ff360_employee_sync_state(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),revision bigint NOT NULL DEFAULT 0,snapshot_hash text,last_success_at timestamptz,row_count integer NOT NULL DEFAULT 0);
INSERT INTO ff_private.ff360_employee_sync_state(singleton) VALUES(true);
ALTER TABLE ff_private.ff360_employee_master_refs ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_employee_sync_state ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_employee_master_refs,ff_private.ff360_employee_sync_state FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_employee_accept_snapshot(p jsonb,p_revision bigint) RETURNS integer LANGUAGE plpgsql SET search_path TO '' AS $fn$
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
 UPDATE ff_private.ff360_employee_sync_state SET revision=p_revision,snapshot_hash=h,last_success_at=clock_timestamp(),row_count=n WHERE singleton;
 RETURN n;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_employee_accept_snapshot(jsonb,bigint) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE rows jsonb;p jsonb;n int;
BEGIN
 BEGIN
 rows:=jsonb_build_array(jsonb_build_object('employee_code','FF-EMP-9999','master',jsonb_build_object('name','QA only','branch',NULL,'duties',NULL,'phone',NULL,'regular_hours',NULL,'weekly_rest',NULL,'data_source',NULL,'schedule_source',NULL),'salary_reference',NULL));
 p:=jsonb_build_object('schema_version',1,'rows',rows,'hash',encode(extensions.digest(rows::text,'sha256'),'hex'));
 n:=ff_private.ff360_employee_accept_snapshot(p,1);
 IF n<>1 THEN RAISE EXCEPTION 'employee count failed';END IF;
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_employee_master_refs WHERE employee_code='FF-EMP-9999' AND source_present) THEN RAISE EXCEPTION 'employee mirror failed';END IF;
 BEGIN PERFORM ff_private.ff360_employee_accept_snapshot(p||jsonb_build_object('hash',repeat('0',64)),2);RAISE EXCEPTION 'corrupt accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback QA';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_employee_master_refs) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;