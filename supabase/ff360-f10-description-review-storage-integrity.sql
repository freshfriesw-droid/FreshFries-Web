-- Applied migration 20261204070806
-- F10 / Decision 61: enforce the already-approved description release review binding at storage level.
-- The existing review queue remains blocked_destination_approval. No dispatch, approvals, HTTP calls or policy expansion.
CREATE FUNCTION kh.ff360_description_review_source_guard() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE latest_version bigint;snapshot jsonb;current_content jsonb;current_state text;digest_value text;
BEGIN
 IF NEW.source_record IS DISTINCT FROM 190::bigint OR NEW.source_version IS DISTINCT FROM 236::bigint OR NEW.content_decision IS DISTINCT FROM 61::bigint
 OR NEW.source_hash IS DISTINCT FROM '9532c06178bb2542d7ce4c4572ef67813ade861445034550fcfb41e78027d656'
 OR NEW.state IS DISTINCT FROM 'blocked_destination_approval' OR NEW.field_key IS DISTINCT FROM 'marketing_description'
 OR NOT coalesce((NEW.destination='digital_menu' AND NEW.destination_scope='all_menu') OR (NEW.destination='google_business' AND NEW.destination_scope IN ('cairo','sam_mall','khamseen')),false)
 THEN RAISE EXCEPTION 'description release review outside approved binding' USING ERRCODE='23514';END IF;
 SELECT "المحتوى","الحالة" INTO STRICT current_content,current_state FROM kh."البنود_والمعلومات" WHERE "معرف_البند"=NEW.source_record FOR SHARE;
 SELECT "معرف_النسخة","لقطة_البيانات" INTO STRICT latest_version,snapshot FROM kh."سجل_تعديلات_البنود" WHERE "معرف_البند"=NEW.source_record ORDER BY "معرف_النسخة" DESC LIMIT 1;
 digest_value:=encode(extensions.digest(snapshot::text,'sha256'),'hex');
 IF latest_version IS DISTINCT FROM NEW.source_version OR snapshot->'المحتوى' IS DISTINCT FROM current_content OR digest_value IS DISTINCT FROM NEW.source_hash
 OR current_state IS DISTINCT FROM 'معتمد' OR current_content->>'status' IS DISTINCT FROM 'approved'
 OR NOT EXISTS(SELECT 1 FROM kh."القرارات_والاعتمادات" WHERE "معرف_القرار"=NEW.content_decision AND "الحالة"='معتمد' FOR SHARE)
 THEN RAISE EXCEPTION 'current approved description source required' USING ERRCODE='23514';END IF;
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_description_review_source_guard() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_description_review_source_guard BEFORE INSERT ON kh.ff360_sync_release_review FOR EACH ROW EXECUTE FUNCTION kh.ff360_description_review_source_guard();
CREATE FUNCTION kh.ff360_description_review_immutable() RETURNS trigger
LANGUAGE plpgsql SET search_path TO '' AS $fn$
BEGIN RAISE EXCEPTION 'release review evidence is append-only; use a separately authorized successor workflow' USING ERRCODE='55000';END $fn$;
REVOKE ALL ON FUNCTION kh.ff360_description_review_immutable() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER ff360_description_review_immutable BEFORE UPDATE OR DELETE ON kh.ff360_sync_release_review FOR EACH ROW EXECUTE FUNCTION kh.ff360_description_review_immutable();
DO $qa$
DECLARE digest_value text:='9532c06178bb2542d7ce4c4572ef67813ade861445034550fcfb41e78027d656'; req uuid:=gen_random_uuid(); key_id uuid;existing_rows bigint;hits integer:=0;rejected boolean;
BEGIN
 SELECT count(*) INTO existing_rows FROM kh.ff360_sync_release_review;
 IF existing_rows<>0 THEN RAISE EXCEPTION 'unexpected existing review evidence; fixture must not collide';END IF;
 BEGIN
 rejected:=false;
 BEGIN INSERT INTO kh.ff360_sync_release_review(request_id,source_record,source_version,content_decision,source_hash,destination,destination_scope,field_key) VALUES(gen_random_uuid(),190,236,61,repeat('0',64),'google_business','cairo','marketing_description');EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'forged source digest accepted';END IF;hits:=hits+1;
 rejected:=false;
 BEGIN INSERT INTO kh.ff360_sync_release_review(request_id,source_record,source_version,content_decision,source_hash,destination,destination_scope,field_key) VALUES(gen_random_uuid(),190,235,61,digest_value,'google_business','cairo','marketing_description');EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'wrong source version accepted';END IF;hits:=hits+1;
 rejected:=false;
 BEGIN INSERT INTO kh.ff360_sync_release_review(request_id,source_record,source_version,content_decision,source_hash,destination,destination_scope,field_key) VALUES(gen_random_uuid(),190,236,60,digest_value,'google_business','cairo','marketing_description');EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'wrong decision accepted';END IF;hits:=hits+1;
 rejected:=false;
 BEGIN INSERT INTO kh.ff360_sync_release_review(request_id,source_record,source_version,content_decision,source_hash,destination,destination_scope,field_key) VALUES(gen_random_uuid(),190,236,61,digest_value,'google_business','old_suspended','marketing_description');EXCEPTION WHEN check_violation THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'out-of-scope location accepted';END IF;hits:=hits+1;
 key_id:=kh.ff360_enqueue_description_review(req,236,'google_business','cairo','marketing_description');
 IF NOT EXISTS(SELECT 1 FROM kh.ff360_sync_release_review WHERE id=key_id AND state='blocked_destination_approval') THEN RAISE EXCEPTION 'valid blocked review absent';END IF;hits:=hits+1;
 IF kh.ff360_enqueue_description_review(req,236,'google_business','cairo','marketing_description') IS DISTINCT FROM key_id THEN RAISE EXCEPTION 'replay mismatch';END IF;hits:=hits+1;
 rejected:=false;BEGIN UPDATE kh.ff360_sync_release_review SET state='sent' WHERE id=key_id;EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'review mutation accepted';END IF;hits:=hits+1;
 rejected:=false;BEGIN DELETE FROM kh.ff360_sync_release_review WHERE id=key_id;EXCEPTION WHEN object_not_in_prerequisite_state THEN rejected:=true;END;
 IF NOT rejected THEN RAISE EXCEPTION 'review deletion accepted';END IF;hits:=hits+1;
 IF hits<>8 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='F0Q01',MESSAGE='fixture rollback';
 EXCEPTION WHEN SQLSTATE 'F0Q01' THEN NULL;END;
 IF (SELECT count(*) FROM kh.ff360_sync_release_review)<>existing_rows THEN RAISE EXCEPTION 'review fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_function_privilege(r,'kh.ff360_description_review_source_guard()','EXECUTE') OR has_function_privilege(r,'kh.ff360_description_review_immutable()','EXECUTE')) THEN RAISE EXCEPTION 'client grant';END IF;
END $qa$;

