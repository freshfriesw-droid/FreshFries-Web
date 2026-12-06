-- Rollback-only regression on actual validator and isolated installed trigger.
BEGIN;
SET LOCAL lock_timeout='5s';
CREATE TEMP TABLE ff360_qa_sale_line(id integer primary key,item_name text,a10_offer_name text) ON COMMIT DROP;
INSERT INTO pg_temp.ff360_qa_sale_line VALUES(1,'FF360 QA inactive offer','FF360 QA historic snapshot');
CREATE TRIGGER qa_capture BEFORE INSERT OR UPDATE OF item_name,a10_offer_name ON pg_temp.ff360_qa_sale_line FOR EACH ROW EXECUTE FUNCTION ff_private.a10_capture_offer_name();
DO $qa$
DECLARE name_collision text; denied int:=0; x jsonb;
BEGIN
 IF current_user<>'postgres' OR auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'QA only';END IF;
 IF EXISTS(SELECT 1 FROM public.ff_offers WHERE lower(btrim(name))='ff360 qa inactive offer') OR EXISTS(SELECT 1 FROM public.ff_menu_items WHERE lower(btrim(name))='ff360 qa inactive offer') THEN RAISE EXCEPTION 'Fixture collision';END IF;
 SELECT m.name INTO STRICT name_collision FROM public.ff_menu_items m JOIN public.ff_menu_categories c ON c.id=m.category_id WHERE m.active AND c.active AND NOT EXISTS(SELECT 1 FROM public.ff_offers f WHERE lower(btrim(f.name))=lower(btrim(m.name))) ORDER BY m.id LIMIT 1;
 INSERT INTO public.ff_offers(name,price,active) VALUES('FF360 QA inactive offer',1,false),(name_collision,1,false);
 IF NOT ff_private.ff360_inactive_offer_name('  ff360 QA INACTIVE offer  ') OR ff_private.ff360_inactive_offer_name(name_collision) OR ff_private.ff360_inactive_offer_name(NULL) THEN RAISE EXCEPTION 'Normalized name/collision mismatch';END IF;
 BEGIN PERFORM ff_private.ff360_validate_menu_rows('[{"name":"FF360 QA inactive offer","qty":1,"price":1}]','priced'); RAISE EXCEPTION 'Inactive offer priced line accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'العرض غير نشط ولا يمكن إضافته إلى طلب جديد' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN PERFORM ff_private.ff360_validate_menu_rows('[{"item_name":" FF360 QA INACTIVE offer ","quantity":1,"unit_price":1}]','addition'); RAISE EXCEPTION 'Inactive addition accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'العرض غير نشط ولا يمكن إضافته إلى طلب جديد' THEN RAISE;END IF;denied:=denied+1;END;
 BEGIN INSERT INTO pg_temp.ff360_qa_sale_line VALUES(2,'FF360 QA inactive offer',NULL);RAISE EXCEPTION 'Inactive item trigger accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'العرض غير نشط ولا يمكن إضافته إلى طلب جديد' THEN RAISE;END IF;denied:=denied+1;END;
 INSERT INTO pg_temp.ff360_qa_sale_line VALUES(2,'FF360 QA unrelated manual line',NULL);
 BEGIN UPDATE pg_temp.ff360_qa_sale_line SET item_name='FF360 QA inactive offer' WHERE id=2;RAISE EXCEPTION 'Inactive rename accepted';EXCEPTION WHEN invalid_parameter_value THEN IF SQLERRM<>'العرض غير نشط ولا يمكن إضافته إلى طلب جديد' THEN RAISE;END IF;denied:=denied+1;END;
 UPDATE pg_temp.ff360_qa_sale_line SET a10_offer_name='forged' WHERE id=1;
 IF (SELECT a10_offer_name FROM pg_temp.ff360_qa_sale_line WHERE id=1) IS DISTINCT FROM 'FF360 QA historic snapshot' THEN RAISE EXCEPTION 'Historical snapshot changed';END IF;
 IF ff_private.ff360_validate_menu_rows('[{"name":"FF360 QA unrelated manual line","qty":1,"price":1}]','priced')<>0 OR ff_private.ff360_validate_menu_rows(jsonb_build_array(jsonb_build_object('name',name_collision,'qty',1,'price',1)),'priced')<>0 THEN RAISE EXCEPTION 'Authorized manual workflow changed';END IF;
 INSERT INTO pg_temp.ff360_qa_sale_line VALUES(3,name_collision,'forged');
 IF (SELECT a10_offer_name FROM pg_temp.ff360_qa_sale_line WHERE id=3) IS NOT NULL THEN RAISE EXCEPTION 'Active product misclassified as offer';END IF;
 IF denied<>4 OR has_function_privilege('authenticated','ff_private.ff360_inactive_offer_name(text)','EXECUTE') OR has_function_privilege('anon','ff_private.ff360_inactive_offer_name(text)','EXECUTE') OR has_function_privilege('service_role','ff_private.ff360_inactive_offer_name(text)','EXECUTE') THEN RAISE EXCEPTION 'Guard coverage/grant mismatch';END IF;
END $qa$;
ROLLBACK;
-- Does not establish full activation/sale lifecycle or actual invoice acceptance.
