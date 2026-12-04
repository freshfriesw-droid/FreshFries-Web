-- F7 / Decisions 40,46,65: private local POS draft foundation.
-- No invoice issuance, financial posting, cash collection, new role grants or MicroPOS import.
BEGIN;
CREATE TABLE ff_private.ff360_pos_drafts (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 request_id uuid NOT NULL UNIQUE,
 branch_id uuid NOT NULL REFERENCES public.ff_branches(id),
 created_by uuid NOT NULL REFERENCES public.ff_profiles(user_id),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 business_date date NOT NULL,
 channel text NOT NULL CHECK (channel='local'),
 state text NOT NULL DEFAULT 'draft' CHECK (state='draft'),
 catalog_hash text NOT NULL CHECK (catalog_hash ~ '^[0-9a-f]{64}$'),
 request_hash text NOT NULL CHECK (request_hash ~ '^[0-9a-f]{64}$'),
 item_count integer NOT NULL CHECK (item_count BETWEEN 1 AND 100),
 items_subtotal numeric(18,2) NOT NULL CHECK (items_subtotal>=0),
 lines jsonb NOT NULL CHECK (jsonb_typeof(lines)='array' AND jsonb_array_length(lines)=item_count)
);
ALTER TABLE ff_private.ff360_pos_drafts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ff_private.ff360_pos_drafts FROM PUBLIC,anon,authenticated,service_role;
CREATE INDEX ff360_pos_drafts_branch_date_idx ON ff_private.ff360_pos_drafts(branch_id,business_date,created_at);
CREATE FUNCTION ff_private.ff360_pos_create_local_draft(p_request uuid,p_branch uuid,p_rows jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path TO ''
AS $fn$
DECLARE actor uuid:=auth.uid(); previous ff_private.ff360_pos_drafts%ROWTYPE; created ff_private.ff360_pos_drafts%ROWTYPE; request_digest text; catalog_digest text; validated int; canonical_lines jsonb; subtotal numeric;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) OR p_branch IS NULL THEN RAISE EXCEPTION 'POS draft manager scope required' USING ERRCODE='42501';END IF;
 IF p_request IS NULL OR jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR jsonb_array_length(p_rows) NOT BETWEEN 1 AND 100 OR octet_length(p_rows::text)>250000 THEN RAISE EXCEPTION 'invalid draft request' USING ERRCODE='22023';END IF;
 IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_rows) j WHERE jsonb_typeof(j) IS DISTINCT FROM 'object' OR jsonb_typeof(j->'ff360_option_id') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'ff360_sku') IS DISTINCT FROM 'string' OR jsonb_typeof(j->'qty') IS DISTINCT FROM 'number' OR jsonb_typeof(j->'price') IS DISTINCT FROM 'number' OR length(coalesce(j->>'item_notes',''))>500) THEN RAISE EXCEPTION 'all POS draft rows must be canonical' USING ERRCODE='22023';END IF;
 request_digest:=encode(extensions.digest(jsonb_build_object('branch',p_branch,'rows',p_rows)::text,'sha256'),'hex');
 PERFORM pg_advisory_xact_lock(hashtextextended('ff360-pos-draft:'||p_request::text,0));
 SELECT * INTO previous FROM ff_private.ff360_pos_drafts WHERE request_id=p_request;
 IF FOUND THEN
  IF previous.created_by IS DISTINCT FROM actor OR previous.branch_id IS DISTINCT FROM p_branch OR previous.request_hash IS DISTINCT FROM request_digest THEN RAISE EXCEPTION 'draft idempotency conflict' USING ERRCODE='23505';END IF;
  RETURN jsonb_build_object('id',previous.id,'state',previous.state,'branch_id',previous.branch_id,'business_date',previous.business_date,'item_count',previous.item_count,'items_subtotal',previous.items_subtotal,'catalog_hash',previous.catalog_hash,'lines',previous.lines,'reused',true,'financial_posting',false);
 END IF;
 -- Lock the same singleton that synchronization updates. Validate and capture one consistent revision.
 SELECT snapshot_hash INTO STRICT catalog_digest FROM ff_private.ff360_menu_sync_state WHERE singleton FOR SHARE;
 validated:=ff_private.ff360_validate_menu_rows(p_rows,'priced');
 IF validated<>jsonb_array_length(p_rows) THEN RAISE EXCEPTION 'canonical draft coverage mismatch' USING ERRCODE='22023';END IF;
 SELECT jsonb_agg(jsonb_build_object('option_id',j->>'ff360_option_id','sku',j->>'ff360_sku','name',j->>'name','quantity',(j->>'qty')::numeric,'unit_price',(j->>'price')::numeric,'line_total',(j->>'qty')::numeric*(j->>'price')::numeric,'notes',coalesce(j->>'item_notes',''),'meal_ref',j->>'ff360_ref','addon_id',j->>'ff360_addon_id') ORDER BY n),
 sum((j->>'qty')::numeric*(j->>'price')::numeric)
 INTO canonical_lines,subtotal FROM jsonb_array_elements(p_rows) WITH ORDINALITY e(j,n);
 INSERT INTO ff_private.ff360_pos_drafts(request_id,branch_id,created_by,business_date,channel,catalog_hash,request_hash,item_count,items_subtotal,lines)
 VALUES(p_request,p_branch,actor,public.ff_business_date(now()),'local',catalog_digest,request_digest,validated,subtotal,canonical_lines) RETURNING * INTO created;
 RETURN jsonb_build_object('id',created.id,'state',created.state,'branch_id',created.branch_id,'business_date',created.business_date,'item_count',created.item_count,'items_subtotal',created.items_subtotal,'catalog_hash',created.catalog_hash,'lines',created.lines,'reused',false,'financial_posting',false);
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid; ms uuid; c uuid; cs uuid; branch uuid; other_branch uuid; req uuid:=gen_random_uuid(); rows jsonb; result jsonb; again jsonb; before_count bigint; before_orders bigint; v text;
BEGIN
 SELECT count(*) INTO before_count FROM ff_private.ff360_pos_drafts;
 SELECT count(*) INTO before_orders FROM public.ff_orders;
 SELECT p.user_id,se.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='manager' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT p.user_id,se.id INTO c,cs FROM public.ff_profiles p JOIN auth.sessions se ON se.user_id=p.user_id WHERE p.role='customer_service' AND p.active AND (se.not_after IS NULL OR se.not_after>now()) ORDER BY se.created_at DESC LIMIT 1;
 SELECT id INTO STRICT branch FROM public.ff_branches WHERE code='cairo' AND active;
 SELECT id INTO STRICT other_branch FROM public.ff_branches WHERE code='sam_mall' AND active;
 IF m IS NULL OR c IS NULL THEN RAISE EXCEPTION 'session fixtures unavailable';END IF;
 SELECT jsonb_build_array(jsonb_build_object('name',i.name,'qty',2,'price',i.price,'ff360_option_id',m.option_id,'ff360_sku',m.sku)) INTO STRICT rows FROM ff_private.ff360_menu_sync_map m JOIN public.ff_menu_items i ON i.id=m.luxe_item_id WHERE m.option_id='m1';
 BEGIN
  PERFORM ff_private.ff360_pos_create_local_draft(req,branch,rows); RAISE EXCEPTION 'unclaimed request accepted';
 EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
 BEGIN
  PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
  result:=ff_private.ff360_pos_create_local_draft(req,branch,rows);
  again:=ff_private.ff360_pos_create_local_draft(req,branch,rows);
  IF result->>'state' IS DISTINCT FROM 'draft' OR result->>'financial_posting' IS DISTINCT FROM 'false' OR (result->>'items_subtotal')::numeric<>2*(rows->0->>'price')::numeric OR result->>'id' IS DISTINCT FROM again->>'id' OR again->>'reused' IS DISTINCT FROM 'true' OR (SELECT count(*) FROM ff_private.ff360_pos_drafts)<>before_count+1 THEN RAISE EXCEPTION 'draft or idempotency failed';END IF;
  BEGIN PERFORM ff_private.ff360_pos_create_local_draft(req,other_branch,rows);RAISE EXCEPTION 'cross-branch key reused';EXCEPTION WHEN unique_violation THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_create_local_draft(req,branch,jsonb_set(rows,'{0,qty}','3'));RAISE EXCEPTION 'changed payload accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_create_local_draft(gen_random_uuid(),branch,jsonb_set(rows,'{0,price}','1'));RAISE EXCEPTION 'wrong price accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_create_local_draft(gen_random_uuid(),branch,'[{"name":"manual","qty":1,"price":100}]');RAISE EXCEPTION 'manual draft accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
  BEGIN PERFORM ff_private.ff360_pos_create_local_draft(gen_random_uuid(),gen_random_uuid(),rows);RAISE EXCEPTION 'unknown branch accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
  PERFORM set_config('request.jwt.claim.sub',c::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',c,'session_id',cs,'role','authenticated')::text,true);
  BEGIN PERFORM ff_private.ff360_pos_create_local_draft(gen_random_uuid(),branch,rows);RAISE EXCEPTION 'non-manager request accepted';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
  RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback all draft fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF (SELECT count(*) FROM ff_private.ff360_pos_drafts)<>before_count OR (SELECT count(*) FROM public.ff_orders)<>before_orders THEN RAISE EXCEPTION 'draft fixture residue';END IF;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) r WHERE has_table_privilege(r,'ff_private.ff360_pos_drafts','SELECT') OR has_table_privilege(r,'ff_private.ff360_pos_drafts','INSERT') OR has_function_privilege(r,'ff_private.ff360_pos_create_local_draft(uuid,uuid,jsonb)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected access';END IF;
END $qa$;
COMMIT;
