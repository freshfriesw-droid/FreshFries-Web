BEGIN;
DO $qa$
DECLARE d text;sql text;decision text;u uuid:=gen_random_uuid();sid uuid:=gen_random_uuid();bid uuid;v jsonb;f record;actual text;
BEGIN
 IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'unbound QA required';END IF;
 IF EXISTS(SELECT FROM ff_private.ff360_financial_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'financial gate must remain off';END IF;
 d:=pg_get_functiondef('ff_private.ff360_cashier_pos_readiness()'::regprocedure);
 -- Extract exact implemented SQL and CASE; exercise against inline VALUES, not financial tables.
 sql:=substring(d FROM '(SELECT count\(\*\) FILTER\(WHERE s\.branch_id=desk\.branch_id[^;]+);');
 decision:=substring(d FROM '(CASE WHEN related=0[^;]+END),''financial_gate_enabled''');
 IF sql IS NULL OR decision IS NULL THEN RAISE EXCEPTION 'production classifier missing';END IF;
 sql:=replace(replace(replace(replace(replace(replace(sql,' INTO n,related',''),'ff_private.ff360_cashbox_shifts','fixture'),'desk.branch_id','''b1'''),'desk.code','''desk1'''),'auth.uid()','''u1'''),'s.business_date=day','s.business_date=date ''2026-12-06''');
 FOR f IN SELECT * FROM (VALUES
 ('empty','not_open',$v$(null::text,null::text,null::text,null::date,null::text,null::text)$v$),
 ('current own','open',$v$('b1','desk1','u1',date '2026-12-06','open','development')$v$),
 ('old own','review_required',$v$('b1','desk1','u1',date '2026-12-05','open','development')$v$),
 ('other cashier','review_required',$v$('b1','desk1','u2',date '2026-12-06','open','development')$v$),
 ('own other desk','review_required',$v$('b2','desk2','u1',date '2026-12-06','open','development')$v$),
 ('unrelated','not_open',$v$('b2','desk2','u2',date '2026-12-06','open','development')$v$),
 ('closed','not_open',$v$('b1','desk1','u1',date '2026-12-06','closed','development')$v$),
 ('wrong branch','review_required',$v$('b2','desk1','u1',date '2026-12-06','open','development')$v$),
 ('wrong environment','review_required',$v$('b1','desk1','u1',date '2026-12-06','open','other')$v$),
 ('two conflicts','review_required',$v$('b1','desk1','u2',date '2026-12-06','open','development'),('b2','desk2','u1',date '2026-12-05','open','development')$v$),
 ('multiple related','review_required',$v$('b1','desk1','u1',date '2026-12-06','open','development'),('b2','desk2','u1',date '2026-12-05','open','development')$v$)
 ) x(label,expected,vals) LOOP
 EXECUTE 'WITH fixture(branch_id,desk_code,cashier_id,business_date,state,environment) AS (VALUES '||f.vals||'), counts(n,related) AS ('||sql||') SELECT '||decision||' FROM counts' INTO actual;
 IF actual IS DISTINCT FROM f.expected THEN RAISE EXCEPTION 'shift readiness %: expected %, got %',f.label,f.expected,actual;END IF;
 END LOOP;
 IF ff_private.ff360_cashier_pos_readiness() IS NOT NULL THEN RAISE EXCEPTION 'unbound data exposed';END IF;
 IF EXISTS(SELECT FROM ff_private.ff360_cashbox_shifts WHERE state='open' AND desk_code='cairo_first') THEN RAISE EXCEPTION 'test desk occupied';END IF;
 SELECT branch_id INTO STRICT bid FROM public.ff_luxe_cashier_desks WHERE code='cairo_first' AND active;
 INSERT INTO auth.users(id,email) VALUES(u,'ff360-qa-'||u::text||'@example.invalid');
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(u,'QA isolated','cashier',true);
 INSERT INTO public.ff_user_branches(user_id,branch_id) VALUES(u,bid);
 INSERT INTO public.ff_luxe_cashier_staff_desks(user_id,desk_code) VALUES(u,'cairo_first');
 INSERT INTO auth.sessions(id,user_id,created_at,updated_at,not_after) VALUES(sid,u,now()-interval '1 hour',now(),now()+interval '1 hour');
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','session_id',sid)::text,true);
 v:=ff_private.ff360_cashier_pos_readiness();
 IF v IS NULL OR v->>'shift_status' IS DISTINCT FROM 'not_open' OR v->>'desk_code' IS DISTINCT FROM 'cairo_first' OR v->>'branch_id' IS DISTINCT FROM bid::text OR v->>'can_issue_invoice' IS DISTINCT FROM 'false' OR v->>'financial_gate_enabled' IS DISTINCT FROM 'false' OR v->>'commercial_activation' IS DISTINCT FROM 'false' OR (SELECT count(*) FROM jsonb_object_keys(v))<>11 THEN RAISE EXCEPTION 'actual scoped no-shift projection mismatch';END IF;
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated')::text,true);
 IF ff_private.ff360_cashier_pos_readiness() IS NOT NULL THEN RAISE EXCEPTION 'invalid session disclosed readiness';END IF;
 PERFORM set_config('request.jwt.claims','{}',true);
END $qa$;
ROLLBACK;
