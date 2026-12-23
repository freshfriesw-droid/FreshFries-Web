-- F11 candidate: one customer identity in the reporting center. NOT APPLIED.
-- 1. New and returning customers used the raw phone text, so 777123456 and +967777123456 counted as two
--    people. Use the existing ff_private.customer_phone_key, as the customer directory already does.
-- 2. The returning-customer list read ff_customers, which no function writes, so it was always empty.
--    Read the name saved with each order (ff49_order_details) and apply the same "ordered before" rule as
--    the repeat_customers total. Roles, branch scope and phone masking are unchanged.
-- Exact baseline only; owner, ACL and attributes are preserved. Rollback: *-rollback-candidate.sql.
BEGIN;
SET LOCAL lock_timeout='3s';
DO $guard$
DECLARE
 sig constant regprocedure:=to_regprocedure('ff_private.a10_report_core(date,date,uuid,uuid,uuid,text,text,text)');
 before pg_proc;d text;p text[];pairs text[][];
BEGIN
 SELECT * INTO before FROM pg_proc WHERE oid=sig;
 IF before.oid IS NULL THEN RAISE EXCEPTION 'report routine missing';END IF;
 d:=pg_get_functiondef(sig);
 IF md5(d)<>'58f0cc194b78e5b40fb17a989c62c625' THEN RAISE EXCEPTION 'report baseline changed';END IF;
 IF (SELECT md5(prosrc) FROM pg_proc WHERE oid=to_regprocedure('ff_private.customer_phone_key(text)')) IS DISTINCT FROM '546ac4bac3c9c6c62d6c322e763758d5' THEN
  RAISE EXCEPTION 'customer key baseline changed';END IF;
 pairs:=ARRAY[
  -- The first order of every customer, found once per report instead of once per order.
  -- Plain mobile numbers take the last nine digits directly, exactly as the key function does, which avoids
  -- most function calls.
  ARRAY[' WITH accessible AS MATERIALIZED (',
$new$ WITH customer_keys AS MATERIALIZED (
  SELECT k.id,k.created_at,CASE WHEN k.phone_snapshot ~ '^(00967|[+]?967)?7[0-9]{8}$' THEN right(k.phone_snapshot,9)
    ELSE ff_private.customer_phone_key(k.phone_snapshot) END AS phone_key
  FROM public.ff_orders AS k WHERE nullif(btrim(k.phone_snapshot),'') IS NOT NULL
 ), first_orders AS MATERIALIZED (
  SELECT DISTINCT ON (phone_key) phone_key,id FROM customer_keys ORDER BY phone_key,created_at,id
 ), accessible AS MATERIALIZED ($new$],
  ARRAY['o.customer_id,o.phone_snapshot,','o.phone_snapshot,ck.phone_key,'],
  ARRAY[$old$   (nullif(btrim(o.phone_snapshot),'') IS NOT NULL AND NOT EXISTS
    (SELECT 1 FROM public.ff_orders AS older WHERE older.phone_snapshot=o.phone_snapshot
     AND (older.created_at,older.id)<(o.created_at,o.id))) AS first_customer,$old$,
   '   fo.id IS NOT NULL AS first_customer,'],
  ARRAY[$old$  LEFT JOIN public.ff38_delivery_tasks AS t ON t.order_id=o.id
  WHERE o.order_type='delivery' AND o.business_date BETWEEN v_start AND v_end
   AND ((o.created_at$old$,
$new$  LEFT JOIN public.ff38_delivery_tasks AS t ON t.order_id=o.id
  LEFT JOIN customer_keys AS ck ON ck.id=o.id
  LEFT JOIN first_orders AS fo ON fo.id=o.id
  WHERE o.order_type='delivery' AND o.business_date BETWEEN v_start AND v_end
   AND ((o.created_at$new$],
  ARRAY['count(DISTINCT phone_snapshot) FILTER(WHERE first_customer)','count(DISTINCT phone_key) FILTER(WHERE first_customer)'],
  ARRAY[$old$count(DISTINCT phone_snapshot) FILTER(WHERE NOT first_customer AND nullif(btrim(phone_snapshot),'') IS NOT NULL)$old$,
   'count(DISTINCT phone_key) FILTER(WHERE NOT first_customer)'],
  ARRAY[$old$     FROM (SELECT coalesce(c.name,'عميل') AS customer_name,
        '••••'||right(coalesce(max(s.phone_snapshot),''),4) AS phone_masked,
        count(*) AS orders
       FROM scoped AS s LEFT JOIN public.ff_customers AS c ON c.id=s.customer_id
       WHERE s.customer_id IS NOT NULL GROUP BY s.customer_id,c.name
       ORDER BY orders DESC LIMIT 40) AS x),'[]'::jsonb)$old$,
$new$     FROM (SELECT coalesce((array_agg(btrim(c.customer_name) ORDER BY s.created_at DESC,s.id DESC)
          FILTER(WHERE nullif(btrim(c.customer_name),'') IS NOT NULL))[1],'عميل') AS customer_name,
        '••••'||right(s.phone_key,4) AS phone_masked,
        count(*) AS orders
       FROM scoped AS s LEFT JOIN public.ff49_order_details AS c ON c.order_id=s.id
       WHERE s.phone_key IS NOT NULL GROUP BY s.phone_key HAVING bool_or(NOT s.first_customer)
       ORDER BY orders DESC,s.phone_key LIMIT 40) AS x),'[]'::jsonb)$new$]
 ];
 FOREACH p SLICE 1 IN ARRAY pairs LOOP
  IF (length(d)-length(replace(d,p[1],'')))/length(p[1])<>1 THEN RAISE EXCEPTION 'report anchor mismatch: %',left(p[1],60);END IF;
  d:=replace(d,p[1],p[2]);
 END LOOP;
 EXECUTE d;
 IF md5(pg_get_functiondef(sig))<>'94bc0365324be2c257429ab73744d812' THEN RAISE EXCEPTION 'unexpected report result';END IF;
 IF NOT EXISTS(SELECT 1 FROM pg_proc a WHERE a.oid=sig AND ROW(a.proacl,a.proowner,a.provolatile,a.prosecdef,a.proconfig)
   IS NOT DISTINCT FROM ROW(before.proacl,before.proowner,before.provolatile,before.prosecdef,before.proconfig)) THEN
  RAISE EXCEPTION 'report attributes changed';END IF;
END $guard$;
COMMIT;
