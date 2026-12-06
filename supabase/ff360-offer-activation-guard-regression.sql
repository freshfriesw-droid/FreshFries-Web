-- Development regression: all fixtures and price history rolled back.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE v uuid:='00000000-0000-4000-8000-00000000f512'; before_digest text; before_history text; denied integer:=0;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Administrative QA only';END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE id=v OR name='FF360 QA inactive draft') THEN RAISE EXCEPTION 'Fixture collision';END IF;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(x) ORDER BY id)::text,'[]')) INTO before_digest FROM public.ff_offers x;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(x)::text ORDER BY to_jsonb(x)::text)::text,'[]')) INTO before_history FROM ff_private.a05_catalog_prices x;
 BEGIN INSERT INTO public.ff_offers(id,name,price,active) VALUES(v,'FF360 QA inactive draft',1,true);
 RAISE EXCEPTION 'Active insertion accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM NOT LIKE 'تفعيل العرض متوقف%' THEN RAISE;END IF;denied:=denied+1;END;
 INSERT INTO public.ff_offers(id,name,price) VALUES(v,'FF360 QA inactive draft',1);
 IF (SELECT active FROM public.ff_offers WHERE id=v) IS DISTINCT FROM false THEN RAISE EXCEPTION 'Inactive default failed';END IF;
 UPDATE public.ff_offers SET price=2,name='FF360 QA inactive draft edited' WHERE id=v AND NOT active;
 IF NOT FOUND THEN RAISE EXCEPTION 'Inactive draft editing failed';END IF;
 BEGIN UPDATE public.ff_offers SET active=true WHERE id=v; RAISE EXCEPTION 'Active update accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM NOT LIKE 'تفعيل العرض متوقف%' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN UPDATE public.ff_offers SET active=true,details='{"activation_authorized":true,"ff360_sku":"FF-OFR-999"}' WHERE id=v;RAISE EXCEPTION 'Forged approval accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM NOT LIKE 'تفعيل العرض متوقف%' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN PERFORM public.ff51_offer_save(NULL,'FF360 QA inactive draft',1,true);RAISE EXCEPTION 'Unbound manager accepted';EXCEPTION WHEN insufficient_privilege THEN IF SQLERRM<>'للمدير فقط' THEN RAISE;END IF;denied:=denied+1;END;
 IF denied<>4 OR (SELECT active FROM public.ff_offers WHERE id=v) IS DISTINCT FROM false THEN RAISE EXCEPTION 'Expected four denials';END IF;
 IF has_function_privilege('anon','ff_private.ff360_offer_activation_guard()','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_offer_activation_guard()','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_offer_activation_guard()','EXECUTE') THEN RAISE EXCEPTION 'Guard access widened';END IF;
 RAISE NOTICE 'PASS offer active write denials 4/4; inactive draft create/edit; no direct execute; rollback';
END $qa$;
ROLLBACK;
