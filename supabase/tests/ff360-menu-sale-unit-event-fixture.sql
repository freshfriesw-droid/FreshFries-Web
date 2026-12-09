-- Isolated only. Existing menu receiver + captured event claim/apply bodies.
-- Synthetic credential; never copy or use real Vault data.
DO $$ BEGIN IF current_database()<>'ff360_qa' THEN RAISE EXCEPTION 'disposable QA database required';END IF;END $$;
CREATE SCHEMA vault;
CREATE TABLE vault.decrypted_secrets(name text PRIMARY KEY,decrypted_secret text NOT NULL);
INSERT INTO vault.decrypted_secrets VALUES('ff360_supplier_sync_read_token','qa-event-only');
CREATE TABLE ff_private.ff360_menu_event_state(singleton boolean PRIMARY KEY, requested_revision bigint NOT NULL DEFAULT 0, applied_revision bigint NOT NULL DEFAULT 0, signal_at timestamptz,applied_at timestamptz);
INSERT INTO ff_private.ff360_menu_event_state(singleton) VALUES(true);
CREATE FUNCTION ff_private.ff360_menu_event_claim(p_revision bigint,p_epoch bigint,p_signature text) RETURNS boolean LANGUAGE plpgsql SET search_path TO '' AS $function$
DECLARE fingerprint text;expected text;
BEGIN
 IF p_revision IS NULL OR p_revision<1 OR p_epoch IS NULL OR abs(extract(epoch from clock_timestamp())-p_epoch)>180 OR p_signature IS NULL OR p_signature !~ '^[a-f0-9]{64}$' THEN RAISE EXCEPTION 'invalid menu signal' USING ERRCODE='42501';END IF;
 SELECT encode(extensions.digest(decrypted_secret,'sha256'),'hex') INTO STRICT fingerprint FROM vault.decrypted_secrets WHERE name='ff360_supplier_sync_read_token';
 expected:=encode(extensions.hmac('menu-v1:'||p_revision::text||':'||p_epoch::text,fingerprint,'sha256'),'hex');
 IF expected IS DISTINCT FROM p_signature THEN RAISE EXCEPTION 'invalid menu signal' USING ERRCODE='42501';END IF;
 UPDATE ff_private.ff360_menu_event_state SET requested_revision=greatest(requested_revision,p_revision),signal_at=clock_timestamp() WHERE singleton AND p_revision>applied_revision;
 RETURN FOUND;
END $function$;
CREATE FUNCTION ff_private.ff360_menu_event_apply(p_revision bigint,p_payload jsonb) RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' AS $function$
DECLARE st ff_private.ff360_menu_event_state%ROWTYPE;n int;
BEGIN
 SELECT * INTO STRICT st FROM ff_private.ff360_menu_event_state WHERE singleton FOR UPDATE;
 IF p_revision IS NULL OR p_revision>st.requested_revision THEN RAISE EXCEPTION 'menu event not claimed' USING ERRCODE='42501';END IF;
 IF p_revision<=st.applied_revision THEN RETURN jsonb_build_object('status','unchanged','revision',st.applied_revision);END IF;
 n:=ff_private.ff360_menu_accept(p_payload);
 UPDATE ff_private.ff360_menu_event_state SET applied_revision=p_revision,applied_at=clock_timestamp() WHERE singleton;
 RETURN jsonb_build_object('status','applied','revision',p_revision,'updated_items',n);
END $function$;
REVOKE ALL ON FUNCTION ff_private.ff360_menu_event_claim(bigint,bigint,text),ff_private.ff360_menu_event_apply(bigint,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.qa_public_menu_payload() RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $fixture$
 SELECT jsonb_build_object('version','V14','allergyStatus','hidden','serverNow',clock_timestamp(),'options',jsonb_object_agg(payload->>'option_id',jsonb_build_object('sku',payload->>'sku','unit',payload->'unit','requiresMeal',payload->'requiresMeal','linkAddonIds',payload->'linkAddonIds','price',100,'available',true,'name','QA '||(payload->>'sku'),'desc','QA','badge',null)),'rules','{}'::jsonb,'offers','[]'::jsonb,'onionOptions','["بصل عادي","بصل مكرمل"]'::jsonb,'addonSkus',(select jsonb_object_agg(id,sku) from (select payload->>'sku' sku,id from ff_private.qa_units cross join lateral jsonb_array_elements_text(payload->'linkAddonIds') id union all select 'FF-ADD-008','white_bread' union all select 'FF-ADD-009','brown_bread') x)) FROM ff_private.qa_units;
$fixture$;
REVOKE ALL ON FUNCTION ff_private.qa_public_menu_payload() FROM PUBLIC,anon,authenticated,service_role;
