-- F7/F8/F11: read-only development POS-to-journal reconciliation; no commercial activation.
-- Applied migration 20261204061403. QA 7/7; fixture rollback verified.
BEGIN;
CREATE VIEW ff_private.ff360_pos_journal_review WITH (security_invoker=true) AS
WITH src AS (
         SELECT 'invoice'::text AS source_kind,
            i.id AS source_id,
            i.branch_id,
            i.business_date,
            i.total AS source_amount
           FROM ff_private.ff360_pos_invoices i
        UNION ALL
         SELECT 'collection'::text,
            c.id,
            c.branch_id,
            s_1.business_date,
            c.amount
           FROM ff_private.ff360_pos_collections c
             JOIN ff_private.ff360_cashbox_shifts s_1 ON s_1.id = c.shift_id
        UNION ALL
         SELECT 'refund'::text,
            r_1.id,
            r_1.branch_id,
            s_1.business_date,
            r_1.amount
           FROM ff_private.ff360_pos_refunds r_1
             JOIN ff_private.ff360_cashbox_shifts s_1 ON s_1.id = r_1.shift_id
        )
 SELECT s.source_kind,
    s.source_id,
    s.branch_id,
    s.business_date,
    s.source_amount,
    e.id AS journal_id,
    r.id AS reversal_id,
        CASE
            WHEN e.id IS NULL THEN 'unposted'::text
            WHEN NOT e.sealed OR e.branch_id IS DISTINCT FROM s.branch_id OR e.business_date IS DISTINCT FROM s.business_date OR l.n < 2 OR l.n > 100 OR l.dr IS DISTINCT FROM s.source_amount OR l.cr IS DISTINCT FROM s.source_amount THEN 'review_required'::text
            WHEN r.id IS NOT NULL AND (NOT r.sealed OR r.branch_id IS DISTINCT FROM e.branch_id OR r.business_date < e.business_date OR rl.n IS DISTINCT FROM l.n OR rl.dr IS DISTINCT FROM l.cr OR rl.cr IS DISTINCT FROM l.dr OR (EXISTS ( SELECT 1
               FROM ff_private.ff360_gl_lines a
                 LEFT JOIN ff_private.ff360_gl_lines b ON b.entry_id = r.id AND b.line_no = a.line_no
              WHERE a.entry_id = e.id AND (b.id IS NULL OR a.account_id IS DISTINCT FROM b.account_id OR a.account_code_snapshot IS DISTINCT FROM b.account_code_snapshot OR a.account_name_snapshot IS DISTINCT FROM b.account_name_snapshot OR a.debit IS DISTINCT FROM b.credit OR a.credit IS DISTINCT FROM b.debit)))) THEN 'review_required'::text
            WHEN r.id IS NOT NULL THEN 'reversed_accounting_review_source_unchanged'::text
            ELSE 'posted_development'::text
        END AS posting_status
   FROM src s
     LEFT JOIN ff_private.ff360_gl_entries e ON e.source_kind = s.source_kind AND
        CASE s.source_kind
            WHEN 'invoice'::text THEN e.source_invoice_id
            WHEN 'collection'::text THEN e.source_collection_id
            WHEN 'refund'::text THEN e.source_refund_id
            ELSE NULL::uuid
        END = s.source_id
     LEFT JOIN ff_private.ff360_gl_entries r ON r.reversal_of = e.id
     LEFT JOIN LATERAL ( SELECT count(*) AS n,
            sum(ff360_gl_lines.debit) AS dr,
            sum(ff360_gl_lines.credit) AS cr
           FROM ff_private.ff360_gl_lines
          WHERE ff360_gl_lines.entry_id = e.id) l ON true
     LEFT JOIN LATERAL ( SELECT count(*) AS n,
            sum(ff360_gl_lines.debit) AS dr,
            sum(ff360_gl_lines.credit) AS cr
           FROM ff_private.ff360_gl_lines
          WHERE ff360_gl_lines.entry_id = r.id) rl ON true;
REVOKE ALL ON ff_private.ff360_pos_journal_review FROM PUBLIC,anon,authenticated,service_role;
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
 -- Counts only, through the existing scoped manager contract; no source amounts or identifiers exposed.
 RETURN result || jsonb_build_object('pos_journal_review',(
 SELECT jsonb_build_object('source','ff360_pos_journal_review','mode','development_reconciliation_only','events',count(*),
 'unposted',count(*) FILTER(WHERE posting_status='unposted'),
 'posted',count(*) FILTER(WHERE posting_status='posted_development'),
 'reversed',count(*) FILTER(WHERE posting_status='reversed_accounting_review_source_unchanged'),
 'review_required',count(*) FILTER(WHERE posting_status='review_required'))
 FROM ff_private.ff360_pos_journal_review v
 WHERE ff_private.ff360_is_operating_branch(v.branch_id) AND (p_branch IS NULL OR v.branch_id=p_branch)));
END $function$;
COMMIT;
