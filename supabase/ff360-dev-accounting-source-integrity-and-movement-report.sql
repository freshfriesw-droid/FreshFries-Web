-- F8 cross-check source events and add movement-only trial report. No opening balances or real mapping.
BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_gl_validate_balance()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $fn$
DECLARE entry_key uuid; e ff_private.ff360_gl_entries%ROWTYPE; n int; dr numeric;cr numeric; source_total numeric; source_branch uuid; source_date date; original ff_private.ff360_gl_entries%ROWTYPE;
BEGIN
 IF TG_TABLE_NAME='ff360_gl_entries' THEN entry_key:=NEW.id; ELSE entry_key:=NEW.entry_id;END IF;
 SELECT * INTO e FROM ff_private.ff360_gl_entries WHERE id=entry_key;
 SELECT count(*),coalesce(sum(debit),0),coalesce(sum(credit),0) INTO n,dr,cr FROM ff_private.ff360_gl_lines WHERE entry_id=entry_key;
 IF e.sealed IS DISTINCT FROM true OR n NOT BETWEEN 2 AND 100 OR dr<=0 OR dr<>cr THEN RAISE EXCEPTION 'journal entry must be sealed and balanced' USING ERRCODE='23514';END IF;
 IF e.source_kind='invoice' THEN SELECT i.total,i.branch_id,i.business_date INTO source_total,source_branch,source_date FROM ff_private.ff360_pos_invoices i WHERE i.id=e.source_invoice_id;
 ELSIF e.source_kind='collection' THEN SELECT c.amount,c.branch_id,s.business_date INTO source_total,source_branch,source_date FROM ff_private.ff360_pos_collections c JOIN ff_private.ff360_cashbox_shifts s ON s.id=c.shift_id WHERE c.id=e.source_collection_id;
 ELSIF e.source_kind='refund' THEN SELECT r.amount,r.branch_id,s.business_date INTO source_total,source_branch,source_date FROM ff_private.ff360_pos_refunds r JOIN ff_private.ff360_cashbox_shifts s ON s.id=r.shift_id WHERE r.id=e.source_refund_id;
 ELSIF e.source_kind='reversal' THEN
  SELECT * INTO original FROM ff_private.ff360_gl_entries WHERE id=e.reversal_of;
  IF original.sealed IS DISTINCT FROM true OR original.source_kind='reversal' OR original.branch_id IS DISTINCT FROM e.branch_id OR original.business_date>e.business_date OR (SELECT count(*) FROM ff_private.ff360_gl_lines WHERE entry_id=original.id)<>n OR EXISTS(
  SELECT 1 FROM ff_private.ff360_gl_lines a LEFT JOIN ff_private.ff360_gl_lines b ON b.entry_id=e.id AND b.line_no=a.line_no WHERE a.entry_id=original.id AND (b.id IS NULL OR ROW(a.account_id,a.account_code_snapshot,a.account_name_snapshot,a.debit,a.credit) IS DISTINCT FROM ROW(b.account_id,b.account_code_snapshot,b.account_name_snapshot,b.credit,b.debit))) THEN RAISE EXCEPTION 'reversal is not an exact inverse' USING ERRCODE='23514';END IF;
 END IF;
 IF e.source_kind IN ('invoice','collection','refund') AND (source_total IS DISTINCT FROM dr OR source_branch IS DISTINCT FROM e.branch_id OR source_date IS DISTINCT FROM e.business_date) THEN RAISE EXCEPTION 'journal does not match source event' USING ERRCODE='23514';END IF;
 RETURN NULL;
END $fn$;
CREATE VIEW ff_private.ff360_gl_movement_by_account WITH(security_invoker=true,security_barrier=true) AS
SELECT e.branch_id,e.business_date,l.account_id,l.account_code_snapshot,l.account_name_snapshot,
 sum(l.debit) debit_movements,sum(l.credit) credit_movements,sum(l.debit-l.credit) net_movements,count(DISTINCT e.id) journal_count
FROM ff_private.ff360_gl_entries e JOIN ff_private.ff360_gl_lines l ON l.entry_id=e.id
WHERE e.sealed GROUP BY e.branch_id,e.business_date,l.account_id,l.account_code_snapshot,l.account_name_snapshot;
REVOKE ALL ON ff_private.ff360_gl_movement_by_account FROM PUBLIC,anon,authenticated,service_role;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;ca uuid;desk text;shift uuid;draft uuid;inv uuid;pay uuid;refid uuid;v jsonb;rows jsonb;cash uuid;receivable uuid;revenue uuid;returns uuid;gl_invoice uuid;gl_payment uuid;gl_refund uuid;gl_reversal uuid;ls jsonb;dt date:=public.ff_business_date(now());total numeric;raw_entry uuid;
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks a ON a.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 SELECT id INTO b2 FROM public.ff_branches WHERE id<>b AND active AND code IN ('cairo','sam_mall','khamseen') LIMIT 1;
 IF m IS NULL OR ca IS NULL OR b2 IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 UPDATE ff_private.ff360_gl_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-CASH','QA cash','asset','QA only mapping') RETURNING id INTO cash;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-AR','QA receivable','asset','QA only mapping') RETURNING id INTO receivable;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-REV','QA revenue','revenue','QA only mapping') RETURNING id INTO revenue;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-RETURN','QA return','expense','QA only mapping') RETURNING id INTO returns;
 v:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,0,'QA zero evidence');
 shift:=ff_private.ff360_cashbox_open_dev_shift(b,(v->>'id')::uuid,'QA approval');
 SELECT jsonb_build_array(jsonb_build_object('name',i.name,'qty',2,'price',i.price,'ff360_option_id',a.option_id,'ff360_sku',a.sku)) INTO STRICT rows FROM ff_private.ff360_menu_sync_map a JOIN public.ff_menu_items i ON i.id=a.luxe_item_id WHERE a.option_id='m1';
 v:=ff_private.ff360_pos_create_local_draft(gen_random_uuid(),b,rows);draft:=(v->>'id')::uuid;total:=(v->>'items_subtotal')::numeric;
 inv:=ff_private.ff360_pos_issue_dev_invoice(gen_random_uuid(),b,draft,shift);
 pay:=ff_private.ff360_pos_collect_dev(gen_random_uuid(),b,inv,shift,'cash',total);
 refid:=ff_private.ff360_pos_refund_dev(gen_random_uuid(),b,pay,shift,100,'QA return','QA approval');
 ls:=jsonb_build_array(jsonb_build_object('account_id',receivable,'debit',total,'credit',0),jsonb_build_object('account_id',revenue,'debit',0,'credit',total));
 gl_invoice:=ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'invoice',inv,NULL,'QA invoice entry','QA only mapping',ls);
 BEGIN PERFORM ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'invoice',inv,NULL,'QA duplicate entry','QA only mapping',ls);RAISE EXCEPTION 'duplicate invoice posting accepted';EXCEPTION WHEN unique_violation THEN NULL;END;
 BEGIN PERFORM ff_private.ff360_gl_post_dev(gen_random_uuid(),b2,dt,'invoice',inv,NULL,'QA wrong branch entry','QA only mapping',ls);RAISE EXCEPTION 'wrong branch posting accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 ls:=jsonb_build_array(jsonb_build_object('account_id',cash,'debit',total,'credit',0),jsonb_build_object('account_id',receivable,'debit',0,'credit',total));
 BEGIN PERFORM ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'collection',pay,NULL,'QA mismatched amount','QA only mapping',jsonb_set(jsonb_set(ls,'{0,debit}',to_jsonb(total+1)),'{1,credit}',to_jsonb(total+1)));RAISE EXCEPTION 'mismatched collection amount accepted';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 gl_payment:=ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'collection',pay,NULL,'QA collection entry','QA only mapping',ls);
 ls:=jsonb_build_array(jsonb_build_object('account_id',returns,'debit',100,'credit',0),jsonb_build_object('account_id',cash,'debit',0,'credit',100));
 gl_refund:=ff_private.ff360_gl_post_dev(gen_random_uuid(),b,dt,'refund',refid,NULL,'QA refund entry','QA only mapping',ls);
 SET CONSTRAINTS ALL IMMEDIATE;
 IF (SELECT sum(debit_movements) FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b)<>2*total+100 OR (SELECT sum(credit_movements) FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b)<>2*total+100 OR (SELECT sum(net_movements) FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b)<>0 OR (SELECT sum(net_movements) FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b AND account_id=cash)<>total-100 OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b2) THEN RAISE EXCEPTION 'movement report mismatch';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 gl_reversal:=ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,gl_refund,dt,'QA correction reversal','QA only mapping');
 SET CONSTRAINTS ALL IMMEDIATE;
 IF (SELECT sum(net_movements) FROM ff_private.ff360_gl_movement_by_account WHERE branch_id=b AND account_id=cash)<>total THEN RAISE EXCEPTION 'reversal movement mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback cross-module accounting fixtures';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_accounts) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_lines) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_invoices) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_collections) OR EXISTS(SELECT 1 FROM ff_private.ff360_pos_refunds) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;