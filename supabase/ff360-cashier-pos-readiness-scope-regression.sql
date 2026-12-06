-- F7: rollback-only verification, no synthetic staff or real financial writes.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA context required';END IF;
 IF ff_private.ff360_cashier_pos_readiness() IS NOT NULL THEN RAISE EXCEPTION 'Unbound context leaked cashier readiness';END IF;
 IF has_function_privilege('anon','ff_private.ff360_cashier_pos_readiness()','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_cashier_pos_readiness()','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_cashier_pos_readiness()','EXECUTE') THEN RAISE EXCEPTION 'Private readiness grant leaked';END IF;
END $qa$;
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE denied int:=0; i int;
BEGIN
 FOR i IN 1..2 LOOP
  IF i=2 THEN
   PERFORM set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-00000000f719","role":"authenticated","session_id":"00000000-0000-4000-8000-00000000f720"}',true);
   IF public.ff_step12_session_valid() THEN RAISE EXCEPTION 'Nonexistent session accepted';END IF;
  END IF;
  BEGIN PERFORM public.ff49_snapshot();RAISE EXCEPTION 'Unbound snapshot accepted';EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;END;
 END LOOP;
 IF denied<>2 THEN RAISE EXCEPTION 'Expected two denial cases';END IF;
END $qa$;
RESET ROLE;
SELECT set_config('request.jwt.claims','',true);
DO $qa$
DECLARE p jsonb; l jsonb:='[{"name":"QA receipt","quantity":2,"unit_price":12.25,"line_total":24.50}]';m jsonb:='{"cash":{"collected":10,"refunded":2},"wallet":{"collected":5.25,"refunded":0.25},"bank":{"collected":0,"refunded":0}}';x jsonb;
BEGIN
 IF ff_private.ff360_cashier_pos_readiness() IS NOT NULL THEN RAISE EXCEPTION 'Reset context leaked readiness';END IF;
 p:=ff_private.ff360_pos_receipt_amounts(l,24.50,3,m);
 IF p IS NULL OR (p->>'total')::numeric<>27.50 OR (p->>'collected')::numeric<>15.25 OR (p->>'refunded')::numeric<>2.25 OR (p->>'net_collected')::numeric<>13 OR (p->>'uncollected_before_refunds')::numeric<>12.25 THEN RAISE EXCEPTION 'Mixed payment reconciliation mismatch';END IF;
 FOR x IN SELECT value FROM jsonb_array_elements(jsonb_build_array(m-'bank',m||'{"extra":{}}',jsonb_set(m,'{cash,refunded}','11'),jsonb_set(m,'{cash,collected}','28'),jsonb_set(m,'{cash,collected}','10.001'),jsonb_set(m,'{cash,collected}','"10"'))) LOOP
  IF ff_private.ff360_pos_receipt_amounts(l,24.50,3,x) IS NOT NULL THEN RAISE EXCEPTION 'Invalid payment accepted';END IF;
 END LOOP;
 IF ff_private.ff360_pos_receipt_amounts(l,24.51,3,m) IS NOT NULL OR ff_private.ff360_pos_receipt_amounts(l,24.50,-1,m) IS NOT NULL OR ff_private.ff360_pos_receipt_amounts(jsonb_set(l,'{0,line_total}','24.51'),24.50,3,m) IS NOT NULL THEN RAISE EXCEPTION 'Invalid invoice accepted';END IF;
END $qa$;
ROLLBACK;
-- Positive real cashier/desk/shift and printing acceptance still required. No gate activation.
