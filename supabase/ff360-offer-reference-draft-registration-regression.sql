-- Rollback-only development QA. No live offer registration, permission or transaction effect.
BEGIN;
SET LOCAL lock_timeout='5s';
DO $qa$
DECLARE s jsonb; o jsonb; c jsonb; h text; t timestamptz; reg jsonb; v uuid; br uuid; other_br uuid; denied int:=0; n int;
BEGIN
 IF NOT ff_private.ff360_offer_reference_admin() THEN RAISE EXCEPTION 'QA only';END IF;
 SELECT snapshot INTO s FROM ff_private.ff360_menu_sync_state WHERE singleton FOR UPDATE;
 SELECT id INTO STRICT br FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO STRICT other_br FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE name='FF360 QA central reference' OR details#>>'{ff360_reference,sku}'='FF-OFR-999') THEN RAISE EXCEPTION 'Fixture collision';END IF;
 o:=jsonb_build_object('id','ofr_FF-OFR-999','sku','FF-OFR-999','name','FF360 QA central reference','price',123,'startsAt',to_char((clock_timestamp()-interval '1 minute') AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'endsAt',to_char((clock_timestamp()+interval '1 hour') AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'imagePath','offers/fixture.webp','branches',jsonb_build_array('شارع القاهرة'),'items',jsonb_build_array(jsonb_build_object('name','QA item','qty',2,'sku','FF-MN-001')));
 n:=ff_private.ff360_menu_accept(s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers',jsonb_build_array(o)));
 SELECT source_at,offer_review#>'{mapping_preview,rows,0}' INTO t,c FROM ff_private.ff360_menu_sync_state WHERE singleton;
 h:=encode(extensions.digest(c::text,'sha256'),'hex');
 IF n<>0 OR c->>'sku' IS DISTINCT FROM 'FF-OFR-999' THEN RAISE EXCEPTION 'Accepted fixture mismatch';END IF;
 BEGIN PERFORM ff_private.ff360_register_offer_reference_draft('FF-OFR-999',t,repeat('0',64));RAISE EXCEPTION 'Wrong hash accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'Reference changed or outside validity window' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN PERFORM ff_private.ff360_register_offer_reference_draft('FF-OFR-999',t-interval '1 second',h);RAISE EXCEPTION 'Wrong timestamp accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'Source stale or changed' THEN RAISE;END IF;denied:=denied+1;END;
 INSERT INTO public.ff_offers(name,price) VALUES('FF360 QA central reference',1);
 BEGIN PERFORM ff_private.ff360_register_offer_reference_draft('FF-OFR-999',t,h);RAISE EXCEPTION 'Manual collision accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM<>'Existing manual draft conflicts; explicit reconciliation required' THEN RAISE;END IF;denied:=denied+1;END;
 DELETE FROM public.ff_offers WHERE name='FF360 QA central reference' AND NOT (details ? 'ff360_reference');
 reg:=ff_private.ff360_register_offer_reference_draft('FF-OFR-999',t,h);
 v:=(reg->>'id')::uuid;
 IF reg->>'status'<>'registered_inactive' OR reg->'activation_authorized' IS DISTINCT FROM 'false'::jsonb OR NOT EXISTS(SELECT 1 FROM public.ff_offers WHERE id=v AND NOT active AND price=123 AND details#>>'{ff360_reference,hash}'=h) THEN RAISE EXCEPTION 'Registration failed';END IF;
 IF ff_private.ff360_register_offer_reference_draft('FF-OFR-999',t,h) IS DISTINCT FROM jsonb_build_object('id',v,'status','already_registered','activation_authorized',false) THEN RAISE EXCEPTION 'Idempotence failed';END IF;
 IF ff_private.ff360_offer_reference_status(v,br) IS DISTINCT FROM '{"status":"registered_requires_review","activation_authorized":false,"sellable":false}'::jsonb OR ff_private.ff360_offer_reference_status(v,other_br)->>'status'<>'outside_branch' THEN RAISE EXCEPTION 'Branch status failed';END IF;
 BEGIN UPDATE public.ff_offers SET price=124 WHERE id=v;RAISE EXCEPTION 'Price rewrite accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM<>'بيانات العرض المرجعي محفوظة من المصدر المركزي' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN UPDATE public.ff_offers SET details=details-'ff360_reference' WHERE id=v;RAISE EXCEPTION 'Reference removal accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM<>'بيانات العرض المرجعي محفوظة من المصدر المركزي' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN UPDATE public.ff_offers SET details=jsonb_set(details,'{image_path}','"offer/replacement.webp"') WHERE id=v;RAISE EXCEPTION 'Image replacement accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM<>'بيانات العرض المرجعي محفوظة من المصدر المركزي' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN DELETE FROM public.ff_offers WHERE id=v;RAISE EXCEPTION 'Archive deletion accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM<>'لا يمكن حذف مرجع العرض المركزي؛ تحفظ هويته للأرشفة' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN UPDATE public.ff_offers SET active=true WHERE id=v;RAISE EXCEPTION 'Activation accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM NOT LIKE 'تفعيل العرض متوقف%' THEN RAISE;END IF;denied:=denied+1;END;
 o:=o||jsonb_build_object('price',125);
 n:=ff_private.ff360_menu_accept(s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers',jsonb_build_array(o)));
 IF ff_private.ff360_offer_reference_status(v,br)->>'status'<>'reference_changed' THEN RAISE EXCEPTION 'Changed reference not detected';END IF;
 n:=ff_private.ff360_menu_accept(s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers','[]'::jsonb));
 IF ff_private.ff360_offer_reference_status(v,br)->>'status'<>'not_current_source' OR NOT EXISTS(SELECT 1 FROM public.ff_offers WHERE id=v AND NOT active) THEN RAISE EXCEPTION 'Source disappearance/archive failed';END IF;
 -- Expired source can never be newly registered even if a historical source payload is syntactically valid.
 o:=o||jsonb_build_object('id','ofr_FF-OFR-998','sku','FF-OFR-998','name','FF360 QA expired reference','startsAt',to_char((clock_timestamp()-interval '2 hours') AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),'endsAt',to_char((clock_timestamp()-interval '1 second') AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'));
 n:=ff_private.ff360_menu_accept(s||jsonb_build_object('allergyStatus','hidden','serverNow',clock_timestamp(),'offers',jsonb_build_array(o)));
 SELECT source_at INTO t FROM ff_private.ff360_menu_sync_state WHERE singleton;
 BEGIN PERFORM ff_private.ff360_register_offer_reference_draft('FF-OFR-998',t,repeat('0',64));RAISE EXCEPTION 'Expired source registered';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM NOT IN ('Reference missing or ambiguous','Source stale or changed') THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN INSERT INTO public.ff_offers(name,price,details) VALUES('FF360 QA malformed reference',1,'{"ff360_reference":{"activation_authorized":false}}');RAISE EXCEPTION 'Malformed metadata accepted';EXCEPTION WHEN check_violation THEN IF SQLERRM<>'Invalid reference metadata' THEN RAISE;END IF;denied:=denied+1;END;
 IF denied<>10 THEN RAISE EXCEPTION 'Expected ten denials; got %',denied;END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE active) OR has_function_privilege('anon','ff_private.ff360_register_offer_reference_draft(text,timestamptz,text)','EXECUTE') OR has_function_privilege('authenticated','ff_private.ff360_register_offer_reference_draft(text,timestamptz,text)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_register_offer_reference_draft(text,timestamptz,text)','EXECUTE') THEN RAISE EXCEPTION 'Unexpected activation or grant';END IF;
END $qa$;
ROLLBACK;
