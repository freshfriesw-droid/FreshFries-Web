-- Synthetic check for ff360-f11-report-customer-identity-candidate.sql. Everything is rolled back.
-- Run after the candidate, on an isolated copy. It fails on the previous routine.
BEGIN;
DO $qa$
DECLARE
 m uuid:=gen_random_uuid();sup uuid:=gen_random_uuid();cs uuid:=gen_random_uuid();b1 uuid;b2 uuid;d1 constant date:=date '2020-03-01';d2 constant date:=date '2020-03-02';
 r jsonb;n bigint:=9000000000;
BEGIN
 SELECT id INTO STRICT b1 FROM public.ff_branches WHERE code='cairo';
 SELECT id INTO STRICT b2 FROM public.ff_branches WHERE code='khamseen';
 INSERT INTO auth.users(id,email) SELECT x,'ff360-qa-'||x||'@example.invalid' FROM unnest(ARRAY[m,sup,cs]) x;
 INSERT INTO public.ff_profiles(user_id,display_name,role,active) VALUES(m,'QA m','manager',true),(sup,'QA s','supervisor',true),(cs,'QA c','customer_service',true);
 INSERT INTO public.ff_user_branches(user_id,branch_id) VALUES(sup,b1),(cs,b1);
 CREATE TEMP TABLE qa_o(k text,id uuid DEFAULT gen_random_uuid(),b uuid,phone text,area text,ts timestamptz,day date,cname text) ON COMMIT DROP;
 INSERT INTO qa_o(k,b,phone,area,ts,day,cname) VALUES
  ('a1',b1,'700000001','QA A','2020-03-01 10:00+03',d1,'QA old name'),      -- A: first order, before the window
  ('a2',b1,'+967 700 000 001','QA A','2020-03-02 10:00+03',d2,'QA new name'),-- A again, international form
  ('a3',b1,'٧٠٠٠٠٠٠٠١','QA A','2020-03-02 11:00+03',d2,NULL),               -- A again, Arabic digits, no name
  ('b1',b1,'00967700000002','QA B','2020-03-02 12:00+03',d2,'QA B'),         -- B: new
  ('c1',b1,NULL,'QA C','2020-03-02 13:00+03',d2,'QA no phone'),              -- no phone: never counted
  ('c2',b1,'  ','QA C','2020-03-02 13:10+03',d2,NULL),
  ('d1',b2,'700000004','QA D','2020-03-01 14:00+03',d1,'QA D'),              -- D: first order in another branch
  ('d2',b1,'967700000004','QA D','2020-03-02 14:00+03',d2,'QA D'),
  ('e1',b1,'700000005','QA E','2020-03-02 15:00+03',d2,'QA E'),              -- E: first and second order in the window
  ('e2',b1,'+967700000005','QA E','2020-03-02 16:00+03',d2,'QA E'),
  ('f1',b2,'700000006','QA F','2020-03-02 17:00+03',d2,'QA F');              -- F: new, other branch only
 INSERT INTO public.ff_orders(id,order_number,branch_id,phone_snapshot,area_snapshot,created_by,created_at,business_date,status,items_total,total,order_type)
  SELECT id,n+row_number() OVER(ORDER BY k),b,phone,area,cs,ts,day,'pending',100,100,'delivery' FROM qa_o;
 INSERT INTO public.ff49_order_details(order_id,customer_name) SELECT id,cname FROM qa_o WHERE cname IS NOT NULL
  ON CONFLICT(order_id) DO UPDATE SET customer_name=excluded.customer_name;

 PERFORM set_config('request.jwt.claim.sub',m::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',m,'role','authenticated')::text,true);
 r:=ff_private.a10_report_core(d2,d2,NULL,NULL,NULL,NULL,NULL,NULL);
 ASSERT r#>>'{totals,orders}'='9','order total: '||(r#>>'{totals,orders}');
 ASSERT r#>>'{totals,new_customers}'='3','new B,E,F: '||(r#>>'{totals,new_customers}');
 ASSERT r#>>'{totals,repeat_customers}'='3','returning A,D,E: '||(r#>>'{totals,repeat_customers}');
 ASSERT (SELECT string_agg((a->>'area_name')||(a->>'new_customers'),',' ORDER BY a->>'area_name') FROM jsonb_array_elements(r->'areas') a)='QA A0,QA B1,QA C0,QA D0,QA E1,QA F1','areas: '||(r->>'areas');
 ASSERT jsonb_array_length(r->'customers')=3,'list equals the returning total: '||(r->>'customers');
 ASSERT (r#>'{customers,0}')=jsonb_build_object('customer_name','QA new name','phone_masked','••••0001','orders',2),'latest saved name, merged orders, masked: '||(r#>>'{customers,0}');
 ASSERT r->>'customers' NOT LIKE '%70000%','no full number in the list';

 -- Day one only: later orders do not change who was new.
 r:=ff_private.a10_report_core(d1,d1,NULL,NULL,NULL,NULL,NULL,NULL);
 ASSERT r#>>'{totals,new_customers}'='2' AND r#>>'{totals,repeat_customers}'='0' AND r->'customers'='[]'::jsonb,'day one';

 -- Supervisor sees one branch, but a customer known to another branch is still a returning customer.
 PERFORM set_config('request.jwt.claim.sub',sup::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',sup,'role','authenticated')::text,true);
 r:=ff_private.a10_report_core(d2,d2,NULL,NULL,NULL,NULL,NULL,NULL);
 ASSERT r#>>'{totals,new_customers}'='2' AND r#>>'{totals,repeat_customers}'='3','supervisor: '||(r->>'totals');
 ASSERT jsonb_array_length(r->'customers')=3 AND r->>'customers' NOT LIKE '%QA F%','supervisor list scope';

 -- Customer service gets totals only, as before.
 PERFORM set_config('request.jwt.claim.sub',cs::text,true),set_config('request.jwt.claims',jsonb_build_object('sub',cs,'role','authenticated')::text,true);
 r:=ff_private.a10_report_core(d2,d2,NULL,NULL,NULL,NULL,NULL,NULL);
 ASSERT r->'customers'='[]'::jsonb,'customer service list must stay empty';
 RAISE NOTICE 'F11 customer identity: PASS';
END $qa$;
ROLLBACK;
