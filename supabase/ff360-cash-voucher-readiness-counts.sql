BEGIN;
CREATE OR REPLACE FUNCTION ff_private.ff360_financial_dev_status(p_branch uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE result jsonb; gate_state boolean;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RETURN NULL;END IF;
 SELECT enabled INTO gate_state FROM ff_private.ff360_financial_dev_gate WHERE singleton;
 IF gate_state IS NULL THEN RETURN NULL;END IF;
 WITH scoped AS MATERIALIZED (SELECT id FROM public.ff_branches WHERE ff_private.ff360_is_operating_branch(id) AND (p_branch IS NULL OR id=p_branch)),
 desks AS MATERIALIZED (
 SELECT d.code,EXISTS(SELECT 1 FROM public.ff_luxe_cashier_staff_desks a JOIN public.ff_profiles p ON p.user_id=a.user_id WHERE a.desk_code=d.code AND p.active AND p.role='cashier') assigned
 FROM public.ff_luxe_cashier_desks d JOIN scoped b ON b.id=d.branch_id WHERE d.active
 ), drafts AS MATERIALIZED (SELECT d.channel FROM ff_private.ff360_pos_drafts d JOIN scoped b ON b.id=d.branch_id),
 shifts AS MATERIALIZED (SELECT s.state FROM ff_private.ff360_cashbox_shifts s JOIN scoped b ON b.id=s.branch_id)
 SELECT jsonb_build_object('schema_version',1,'mode','development_only','scope','operating_branches_only','branch_id',p_branch,'as_of',statement_timestamp(),
 'gate_enabled',gate_state,'commercial_activation',false,
 'desks',(SELECT count(*) FROM desks),'assigned_desks',(SELECT count(*) FROM desks WHERE assigned),
 'drafts',(SELECT count(*) FROM drafts),'local_drafts',(SELECT count(*) FROM drafts WHERE channel='local'),'delivery_drafts',(SELECT count(*) FROM drafts WHERE channel='delivery'),'reservation_drafts',(SELECT count(*) FROM drafts WHERE channel='reservation'),
 'opening_proposals',(SELECT count(*) FROM ff_private.ff360_cashbox_opening_drafts x JOIN scoped b ON b.id=x.branch_id),
 'shifts',(SELECT count(*) FROM shifts),'open_shifts',(SELECT count(*) FROM shifts WHERE state='open'),'closed_shifts',(SELECT count(*) FROM shifts WHERE state='closed'),
 'invoices',(SELECT count(*) FROM ff_private.ff360_pos_invoices x JOIN scoped b ON b.id=x.branch_id),
 'collections',(SELECT count(*) FROM ff_private.ff360_pos_collections x JOIN scoped b ON b.id=x.branch_id),
 'refunds',(SELECT count(*) FROM ff_private.ff360_pos_refunds x JOIN scoped b ON b.id=x.branch_id),
 'closings',(SELECT count(*) FROM ff_private.ff360_cashbox_closings x JOIN scoped b ON b.id=x.branch_id),'voucher_receipts',(SELECT count(*) FROM ff_private.ff360_cashbox_vouchers x JOIN scoped b ON b.id=x.branch_id WHERE direction='in'),'voucher_disbursements',(SELECT count(*) FROM ff_private.ff360_cashbox_vouchers x JOIN scoped b ON b.id=x.branch_id WHERE direction='out'),'voucher_posted',(SELECT count(*) FROM ff_private.ff360_voucher_posting_review x JOIN scoped b ON b.id=x.branch_id WHERE posting_status='posted_development'),'voucher_unposted',(SELECT count(*) FROM ff_private.ff360_voucher_posting_review x JOIN scoped b ON b.id=x.branch_id WHERE posting_status='unposted'),'voucher_reversed',(SELECT count(*) FROM ff_private.ff360_voucher_posting_review x JOIN scoped b ON b.id=x.branch_id WHERE posting_status='reversed_accounting_review_cash_unchanged'))
 INTO result;
 RETURN result;
END $function$
;
DO $qa$
DECLARE m uuid;ms uuid;b uuid;b2 uuid;ca uuid;desk text;sh uuid;opening jsonb;v uuid;cash uuid;expense uuid;mp uuid;entry uuid;a jsonb;dt date:=public.ff_business_date(now());
BEGIN
 SELECT p.user_id,s.id INTO m,ms FROM public.ff_profiles p JOIN auth.sessions s ON s.user_id=p.user_id WHERE p.role='manager' AND p.active AND (s.not_after IS NULL OR s.not_after>now()) ORDER BY s.created_at DESC LIMIT 1;
 SELECT d.branch_id,d.code,p.user_id INTO b,desk,ca FROM public.ff_luxe_cashier_desks d JOIN public.ff_luxe_cashier_staff_desks x ON x.desk_code=d.code JOIN public.ff_profiles p ON p.user_id=x.user_id WHERE d.active AND p.active AND p.role='cashier' AND ff_private.ff360_is_operating_branch(d.branch_id) ORDER BY d.code LIMIT 1;
 SELECT id INTO b2 FROM public.ff_branches WHERE id<>b AND ff_private.ff360_is_operating_branch(id) LIMIT 1;
 IF m IS NULL OR ca IS NULL OR b2 IS NULL THEN RAISE EXCEPTION 'fixture unavailable';END IF;
 IF ff_private.ff360_financial_dev_status(NULL) IS NOT NULL THEN RAISE EXCEPTION 'anonymous permitted';END IF;
 BEGIN
 PERFORM set_config('request.jwt.claim.sub',m::text,true);PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',m,'session_id',ms,'role','authenticated')::text,true);
 UPDATE ff_private.ff360_financial_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 UPDATE ff_private.ff360_gl_dev_gate SET enabled=true,acceptance_ref='QA rollback only' WHERE singleton;
 opening:=ff_private.ff360_cashbox_prepare_opening(gen_random_uuid(),b,desk,ca,dt,'QA-'||gen_random_uuid()::text,300,'QA evidence');sh:=ff_private.ff360_cashbox_open_dev_shift(b,(opening->>'id')::uuid,'QA approval');
 PERFORM ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,sh,'in','custody_receipt',100,'QA-REPORT-IN','QA receipt','QA evidence','QA approval');
 v:=ff_private.ff360_cashbox_record_voucher_dev(gen_random_uuid(),b,sh,'out','operating_expense',100,'QA-REPORT-OUT','QA expense','QA evidence','QA approval');
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-VR-CASH','QA cash','asset','QA only') RETURNING id INTO cash;
 INSERT INTO ff_private.ff360_gl_accounts(code,name,account_class,approval_ref) VALUES('QA-VR-EXP','QA expense','expense','QA only') RETURNING id INTO expense;
 INSERT INTO ff_private.ff360_voucher_gl_maps(branch_id,direction,purpose,cash_account_id,counter_account_id,approval_ref) VALUES(b,'out','operating_expense',cash,expense,'QA mapping') RETURNING id INTO mp;
 entry:=ff_private.ff360_gl_post_cash_voucher_dev(gen_random_uuid(),b,v,mp,'QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 a:=public.ff80_dashboard_metrics(b)->'ff360_center'->'financial_development';
 IF a->>'voucher_receipts' IS DISTINCT FROM '1' OR a->>'voucher_disbursements' IS DISTINCT FROM '1' OR a->>'voucher_posted' IS DISTINCT FROM '1' OR a->>'voucher_unposted' IS DISTINCT FROM '1' OR a->>'voucher_reversed' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'voucher report mismatch';END IF;
 a:=public.ff80_dashboard_metrics(b2)->'ff360_center'->'financial_development';
 IF a->>'voucher_receipts' IS DISTINCT FROM '0' OR a->>'voucher_disbursements' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'branch leak';END IF;
 SET CONSTRAINTS ALL DEFERRED;
 PERFORM ff_private.ff360_gl_reverse_dev(gen_random_uuid(),b,entry,dt,'QA correction','QA approval');
 SET CONSTRAINTS ALL IMMEDIATE;
 a:=public.ff80_dashboard_metrics(NULL)->'ff360_center'->'financial_development';
 IF a->>'voucher_posted' IS DISTINCT FROM '0' OR a->>'voucher_reversed' IS DISTINCT FROM '1' OR a->>'voucher_unposted' IS DISTINCT FROM '1' OR a->>'commercial_activation' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'reversal report mismatch';END IF;
 RAISE EXCEPTION USING ERRCODE='ZX001',MESSAGE='rollback report fixture';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;END;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_cashbox_vouchers) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_entries) OR EXISTS(SELECT 1 FROM ff_private.ff360_financial_dev_gate WHERE enabled) OR EXISTS(SELECT 1 FROM ff_private.ff360_gl_dev_gate WHERE enabled) THEN RAISE EXCEPTION 'fixture residue';END IF;
END $qa$;
COMMIT;