-- Rollback-only privacy regression. No actual staff identity or session simulated.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Administrative QA only';END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE id='00000000-0000-4000-8000-00000000f513') THEN RAISE EXCEPTION 'Fixture collision';END IF;
 INSERT INTO public.ff_offers(id,name,price,active) VALUES('00000000-0000-4000-8000-00000000f513','FF360 QA private draft',1,false);
 IF NOT EXISTS(SELECT 1 FROM public.ff_offers WHERE id='00000000-0000-4000-8000-00000000f513') THEN RAISE EXCEPTION 'Fixture absent';END IF;
END $qa$;
SET LOCAL ROLE authenticated;
DO $qa$
DECLARE denied integer:=0; j int; i int; fixture uuid:='00000000-0000-4000-8000-00000000f513';
BEGIN
 IF current_user<>'authenticated' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Unexpected QA role';END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE id=fixture) THEN RAISE EXCEPTION 'Inactive draft visible without manager authority';END IF;
 FOR j IN 1..2 LOOP
  IF j=2 THEN
   PERFORM set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-00000000f514","role":"authenticated","session_id":"00000000-0000-4000-8000-00000000f515"}',true);
   IF public.ff_step12_session_valid() THEN RAISE EXCEPTION 'Nonexistent session validated';END IF;
  END IF;
  FOR i IN 1..6 LOOP
   BEGIN
    CASE i
     WHEN 1 THEN PERFORM public.ff49_catalog();
     WHEN 2 THEN PERFORM public.ff51_manager_catalog();
     WHEN 3 THEN PERFORM public.ff51_offer_save(fixture,'FF360 QA unauthorized',2,false);
     WHEN 4 THEN PERFORM public.ff53_save_menu_image(fixture,'offer/fixture.webp','offer');
     WHEN 5 THEN PERFORM public.ff_a02_catalog_presentation('offer',fixture,1,'standard');
     WHEN 6 THEN PERFORM public.ff_save_catalog_parser_aliases('offer',fixture,NULL,ARRAY['QA']);
    END CASE;
    RAISE EXCEPTION 'Unauthorized RPC accepted %/%',j,i;
   EXCEPTION WHEN insufficient_privilege THEN denied:=denied+1;
   END;
  END LOOP;
 END LOOP;
 IF denied<>12 OR EXISTS(SELECT 1 FROM public.ff_offers WHERE id=fixture) THEN RAISE EXCEPTION 'Privacy denial regression failed';END IF;
END $qa$;
RESET ROLE;
SELECT set_config('request.jwt.claims','',true);
DO $qa$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.ff_offers WHERE id='00000000-0000-4000-8000-00000000f513' AND name='FF360 QA private draft' AND price=1 AND NOT active AND details='{}'::jsonb AND parser_aliases IS NULL) THEN RAISE EXCEPTION 'Fixture unexpectedly mutated';END IF;
 IF (SELECT qual FROM pg_policies WHERE schemaname='public' AND tablename='ff_offers' AND policyname='ff_central_offers_read') IS DISTINCT FROM 'active' THEN RAISE EXCEPTION 'Unexpected read policy';END IF;
END $qa$;
ROLLBACK;
-- Positive real manager/non-manager session acceptance is independent.
