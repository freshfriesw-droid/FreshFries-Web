-- Supplier master mirror, separate from transactional purchasing and financial data.
BEGIN;
ALTER TABLE ff_private.ff360_purchase_supplier_refs ADD COLUMN master_data jsonb,ADD COLUMN source_revision bigint,ADD COLUMN source_present boolean NOT NULL DEFAULT false,ADD COLUMN synced_at timestamptz;
ALTER TABLE ff_private.ff360_purchase_supplier_refs ADD CONSTRAINT ff360_supplier_master_shape CHECK((source_revision IS NULL AND master_data IS NULL AND NOT source_present) OR (source_revision>0 AND jsonb_typeof(master_data)='object' AND synced_at IS NOT NULL));
CREATE TABLE ff_private.ff360_supplier_sync_state(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),revision bigint NOT NULL DEFAULT 0 CHECK(revision>=0),snapshot_hash text,source_changed_at timestamptz,
 checked_at timestamptz,last_success_at timestamptz,last_status text NOT NULL DEFAULT 'not_started',row_count integer NOT NULL DEFAULT 0 CHECK(row_count>=0));
INSERT INTO ff_private.ff360_supplier_sync_state(singleton) VALUES(true);
CREATE TABLE ff_private.ff360_supplier_sync_requests(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),claimed_at timestamptz,finished_at timestamptz,
 status text NOT NULL DEFAULT 'queued' CHECK(status IN ('queued','claimed','success','failed','expired')));
ALTER TABLE ff_private.ff360_supplier_sync_state ENABLE ROW LEVEL SECURITY;
ALTER TABLE ff_private.ff360_supplier_sync_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_supplier_sync_state,ff_private.ff360_supplier_sync_requests FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_supplier_accept_snapshot(p jsonb) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE st ff_private.ff360_supplier_sync_state%ROWTYPE; j jsonb; rev bigint; h text; changed timestamptz; n int; key_id uuid; data jsonb; k text;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR p->>'schema_version' IS DISTINCT FROM '1' OR p->>'source' IS DISTINCT FROM 'bnlwciukxfpsmdbjhclr' OR jsonb_typeof(p->'rows') IS DISTINCT FROM 'array' OR octet_length(p::text)>2000000 THEN RAISE EXCEPTION 'invalid supplier snapshot' USING ERRCODE='22023';END IF;
 rev:=(p->>'revision')::bigint;h:=p->>'hash';changed:=(p->>'changed_at')::timestamptz;n:=jsonb_array_length(p->'rows');
 IF rev IS NULL OR rev<1 OR changed IS NULL OR n>5000 OR h IS DISTINCT FROM encode(extensions.digest((p->'rows')::text,'sha256'),'hex') THEN RAISE EXCEPTION 'supplier snapshot digest or revision invalid' USING ERRCODE='22023';END IF;
 SELECT * INTO STRICT st FROM ff_private.ff360_supplier_sync_state WHERE singleton FOR UPDATE;
 IF rev<st.revision OR (rev=st.revision AND h IS DISTINCT FROM st.snapshot_hash) THEN RAISE EXCEPTION 'stale or conflicting supplier revision' USING ERRCODE='22023';END IF;
 IF rev=st.revision THEN UPDATE ff_private.ff360_supplier_sync_state SET checked_at=clock_timestamp(),last_success_at=clock_timestamp(),last_status='unchanged' WHERE singleton;RETURN jsonb_build_object('revision',rev,'count',n,'status','unchanged');END IF;
 IF (SELECT count(DISTINCT (x->>'supplier_id')::uuid) FROM jsonb_array_elements(p->'rows') a(x))<>n THEN RAISE EXCEPTION 'duplicate or missing supplier identity' USING ERRCODE='22023';END IF;
 FOR j IN SELECT x FROM jsonb_array_elements(p->'rows') a(x) LOOP
 IF jsonb_typeof(j) IS DISTINCT FROM 'object' OR NOT j ?& ARRAY['supplier_id','name','trade_name','materials','phone','whatsapp','address','payment_method','relationship_status','notes','financial_dealing_type','source_code'] OR (j-ARRAY['supplier_id','name','trade_name','materials','phone','whatsapp','address','payment_method','relationship_status','notes','financial_dealing_type','source_code'])<>'{}'::jsonb OR coalesce(length(btrim(j->>'name')),0) NOT BETWEEN 1 AND 300 THEN RAISE EXCEPTION 'supplier field contract invalid' USING ERRCODE='22023';END IF;
 FOR k IN SELECT jsonb_object_keys(j) LOOP IF jsonb_typeof(j->k) NOT IN ('string','null') OR length(j->>k)>8000 THEN RAISE EXCEPTION 'supplier field invalid' USING ERRCODE='22023';END IF;END LOOP;
 key_id:=(j->>'supplier_id')::uuid;data:=j-'supplier_id';
 INSERT INTO ff_private.ff360_purchase_supplier_refs(supplier_id,knowledge_source,knowledge_record_ref,verified,master_data,source_revision,source_present,synced_at)
 VALUES(key_id,'Fresh Fries Knowledge Hub','kh.الموردون/'||key_id::text,false,data,rev,true,clock_timestamp())
 ON CONFLICT(supplier_id) DO UPDATE SET master_data=EXCLUDED.master_data,source_revision=rev,source_present=true,synced_at=clock_timestamp(),
 verified=CASE WHEN ff360_purchase_supplier_refs.master_data IS NOT DISTINCT FROM EXCLUDED.master_data AND ff360_purchase_supplier_refs.source_present THEN ff360_purchase_supplier_refs.verified ELSE false END,
 verification_ref=CASE WHEN ff360_purchase_supplier_refs.master_data IS NOT DISTINCT FROM EXCLUDED.master_data AND ff360_purchase_supplier_refs.source_present THEN ff360_purchase_supplier_refs.verification_ref ELSE NULL END;
 END LOOP;
 UPDATE ff_private.ff360_purchase_supplier_refs r SET source_present=false,verified=false,verification_ref=NULL,synced_at=clock_timestamp(),source_revision=rev
 WHERE r.source_revision IS NOT NULL AND NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p->'rows') a(x) WHERE (x->>'supplier_id')::uuid=r.supplier_id);
 UPDATE ff_private.ff360_supplier_sync_state SET revision=rev,snapshot_hash=h,source_changed_at=changed,checked_at=clock_timestamp(),last_success_at=clock_timestamp(),last_status='applied',row_count=n WHERE singleton;
 RETURN jsonb_build_object('revision',rev,'count',n,'status','applied');
END $fn$;
CREATE FUNCTION ff_private.ff360_supplier_sync_claim(p_id uuid) RETURNS text LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE token text;
BEGIN
 UPDATE ff_private.ff360_supplier_sync_requests SET status='claimed',claimed_at=clock_timestamp() WHERE id=p_id AND status='queued' AND created_at>clock_timestamp()-interval '3 minutes';
 IF NOT FOUND THEN RETURN NULL;END IF;
 SELECT decrypted_secret INTO STRICT token FROM vault.decrypted_secrets WHERE name='ff360_supplier_sync_read_token';
 RETURN token;
END $fn$;
CREATE FUNCTION ff_private.ff360_supplier_sync_finish(p_id uuid,p jsonb) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE r jsonb;
BEGIN
 PERFORM 1 FROM ff_private.ff360_supplier_sync_requests WHERE id=p_id AND status='claimed' AND claimed_at>clock_timestamp()-interval '3 minutes' FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'sync request not eligible' USING ERRCODE='42501';END IF;
 IF p IS NULL THEN
 UPDATE ff_private.ff360_supplier_sync_requests SET status='failed',finished_at=clock_timestamp() WHERE id=p_id;
 UPDATE ff_private.ff360_supplier_sync_state SET last_status='worker_failed',checked_at=clock_timestamp() WHERE singleton;
 RETURN jsonb_build_object('status','failed');
 END IF;
 r:=ff_private.ff360_supplier_accept_snapshot(p);
 UPDATE ff_private.ff360_supplier_sync_requests SET status='success',finished_at=clock_timestamp() WHERE id=p_id;
 RETURN r;
END $fn$;
CREATE FUNCTION ff_private.ff360_supplier_sync_enqueue() RETURNS uuid LANGUAGE plpgsql SET search_path TO '' AS $fn$
DECLARE k uuid;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-supplier-sync',0));
 UPDATE ff_private.ff360_supplier_sync_requests SET status='expired',finished_at=clock_timestamp() WHERE status IN ('queued','claimed') AND created_at<clock_timestamp()-interval '3 minutes';
 IF EXISTS(SELECT 1 FROM ff_private.ff360_supplier_sync_requests WHERE status IN ('queued','claimed')) THEN RETURN NULL;END IF;
 INSERT INTO ff_private.ff360_supplier_sync_requests DEFAULT VALUES RETURNING id INTO k;
 -- Only a short-lived one-use ticket enters pg_net; no supplier data or credential.
 PERFORM net.http_post(url:='https://dmduuidfvqpvmcwgoffi.supabase.co/functions/v1/ff360-supplier-sync-worker',body:=jsonb_build_object('ticket',k),headers:=jsonb_build_object('Content-Type','application/json'),timeout_milliseconds:=15000);
 RETURN k;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_supplier_accept_snapshot(jsonb),ff_private.ff360_supplier_sync_claim(uuid),ff_private.ff360_supplier_sync_finish(uuid,jsonb),ff_private.ff360_supplier_sync_enqueue() FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE id_key uuid:=gen_random_uuid();r jsonb;s jsonb;v jsonb;
BEGIN
 BEGIN
 r:=jsonb_build_array(jsonb_build_object('supplier_id',id_key,'name','QA only','trade_name',NULL,'materials',NULL,'phone',NULL,'whatsapp',NULL,'address',NULL,'payment_method',NULL,'relationship_status',NULL,'notes',NULL,'financial_dealing_type',NULL,'source_code',NULL));
 s:=jsonb_build_object('schema_version',1,'source','bnlwciukxfpsmdbjhclr','revision',1,'changed_at',now(),'rows',r,'hash',encode(extensions.digest(r::text,'sha256'),'hex'));
 v:=ff_private.ff360_supplier_accept_snapshot(s);
 IF v->>'status'<>'applied' OR (SELECT verified FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=id_key) THEN RAISE EXCEPTION 'initial sync failed';END IF;
 IF ff_private.ff360_supplier_accept_snapshot(s)->>'status'<>'unchanged' THEN RAISE EXCEPTION 'repeat failed';END IF;
 r:=jsonb_set(r,'{0,name}','"QA updated"'::jsonb);s:=s||jsonb_build_object('revision',2,'rows',r,'hash',encode(extensions.digest(r::text,'sha256'),'hex'));
 PERFORM ff_private.ff360_supplier_accept_snapshot(s);
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=id_key AND master_data->>'name'='QA updated' AND NOT verified) THEN RAISE EXCEPTION 'update failed';END IF;
 BEGIN PERFORM ff_private.ff360_supplier_accept_snapshot(s||jsonb_build_object('revision',1));RAISE EXCEPTION 'stale accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_supplier_accept_snapshot(s||jsonb_build_object('hash',repeat('0',64)));RAISE EXCEPTION 'corruption accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 r:='[]'::jsonb;s:=s||jsonb_build_object('revision',3,'rows',r,'hash',encode(extensions.digest(r::text,'sha256'),'hex'));
 PERFORM ff_private.ff360_supplier_accept_snapshot(s);
 IF NOT EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=id_key AND NOT source_present AND NOT verified) THEN RAISE EXCEPTION 'missing record not retained';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback supplier fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_purchase_supplier_refs WHERE supplier_id=id_key) OR EXISTS(SELECT 1 FROM ff_private.ff360_supplier_sync_state WHERE revision<>0) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;