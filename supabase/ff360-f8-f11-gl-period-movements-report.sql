-- Applied migration 20261204084825
-- F8/F11: exact period journal movements, not opening/closing balance or commercial profit.
-- Existing branch manager guard, private invoker objects; no ledger data, gates or grants changed.
CREATE VIEW ff_private.ff360_gl_entry_movement_quality WITH (security_invoker=true) AS
SELECT e.id,e.branch_id,e.business_date,e.source_kind,e.sealed,count(l.id) AS line_count,coalesce(sum(l.debit),0) AS debit,coalesce(sum(l.credit),0) AS credit,
 coalesce(e.sealed AND count(l.id) BETWEEN 2 AND 100 AND count(l.id) FILTER(WHERE l.debit::text IN ('NaN','Infinity','-Infinity') OR l.credit::text IN ('NaN','Infinity','-Infinity') OR NOT ((l.debit>0 AND l.credit=0) OR (l.credit>0 AND l.debit=0)))=0 AND sum(l.debit)>0 AND sum(l.debit)=sum(l.credit),false) AS valid
FROM ff_private.ff360_gl_entries e LEFT JOIN ff_private.ff360_gl_lines l ON l.entry_id=e.id GROUP BY e.id,e.branch_id,e.business_date,e.source_kind,e.sealed;
REVOKE ALL ON ff_private.ff360_gl_entry_movement_quality FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION ff_private.ff360_gl_period_movements_dev(p_branch uuid,p_start date,p_end date)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE meta jsonb; result jsonb;
BEGIN
 IF NOT ff_private.ff360_manager_context(p_branch) THEN RAISE EXCEPTION 'manager report scope required' USING ERRCODE='42501';END IF;
 IF p_start IS NULL OR p_end IS NULL OR NOT isfinite(p_start) OR NOT isfinite(p_end) OR p_end<p_start OR p_end-p_start>365 OR p_end>public.ff_business_date(statement_timestamp()) THEN RAISE EXCEPTION 'invalid journal movement period' USING ERRCODE='22023';END IF;
 meta:=jsonb_build_object('schema_version',1,'source','ff360_gl_period_movements_dev','mode','development_period_movements_only','branch_id',p_branch,'start',p_start,'end',p_end,'timezone','Asia/Aden','as_of',statement_timestamp(),'commercial_activation',false,'opening_balances_included',false);
 WITH scoped AS MATERIALIZED(
 SELECT q.* FROM ff_private.ff360_gl_entry_movement_quality q JOIN public.ff_branches b ON b.id=q.branch_id AND ff_private.ff360_is_operating_branch(b.id)
 WHERE q.business_date BETWEEN p_start AND p_end AND (p_branch IS NULL OR q.branch_id=p_branch)
 ), tally AS(
 SELECT count(*) AS entries,count(*) FILTER(WHERE valid) AS valid_entries,count(*) FILTER(WHERE NOT valid) AS review_required,count(*) FILTER(WHERE source_kind='reversal') AS reversal_entries FROM scoped
 ), grouped AS(
 SELECT l.account_id,l.account_code_snapshot,l.account_name_snapshot,count(*) AS line_count,sum(l.debit) AS debit,sum(l.credit) AS credit,greatest(sum(l.debit)-sum(l.credit),0) AS net_debit,greatest(sum(l.credit)-sum(l.debit),0) AS net_credit
 FROM ff_private.ff360_gl_lines l JOIN scoped q ON q.id=l.entry_id
 GROUP BY l.account_id,l.account_code_snapshot,l.account_name_snapshot
 ), amounts AS(
 SELECT count(*) AS snapshot_groups,count(DISTINCT account_id) AS accounts,coalesce(sum(line_count),0) AS lines,sum(debit) AS debit,sum(credit) AS credit,sum(net_debit) AS net_debit,sum(net_credit) AS net_credit,
 coalesce(jsonb_agg(jsonb_build_object('account_id',account_id,'account_code_snapshot',account_code_snapshot,'account_name_snapshot',account_name_snapshot,'line_count',line_count,'debit',debit::text,'credit',credit::text,'net_debit',net_debit::text,'net_credit',net_credit::text) ORDER BY account_code_snapshot,account_id,account_name_snapshot),'[]'::jsonb) AS rows FROM grouped
 )
 SELECT jsonb_build_object('status',CASE WHEN t.entries=0 THEN 'no_movements' WHEN t.review_required>0 OR a.debit IS DISTINCT FROM a.credit OR a.net_debit IS DISTINCT FROM a.net_credit THEN 'review_required' ELSE 'verified_period_movements' END,
 'entries',t.entries,'valid_entries',t.valid_entries,'review_required',t.review_required,'reversal_entries',t.reversal_entries,
 'totals',CASE WHEN t.entries>0 AND t.review_required=0 AND a.debit=a.credit AND a.net_debit=a.net_credit THEN jsonb_build_object('snapshot_groups',a.snapshot_groups,'accounts',a.accounts,'lines',a.lines,'debit',a.debit::text,'credit',a.credit::text,'net_debit',a.net_debit::text,'net_credit',a.net_credit::text) ELSE NULL END,
 'rows',CASE WHEN t.entries>0 AND t.review_required=0 AND a.debit=a.credit AND a.net_debit=a.net_credit THEN a.rows ELSE '[]'::jsonb END)
 INTO result FROM tally t CROSS JOIN amounts a;
 RETURN meta||result;
END $fn$;
REVOKE ALL ON FUNCTION ff_private.ff360_gl_period_movements_dev(uuid,date,date) FROM PUBLIC,anon,authenticated,service_role;
-- Use identical quality and grouping SQL against isolated temporary synthetic data.
CREATE TEMP TABLE ff360_gl_period_qa_entries(id uuid PRIMARY KEY,branch_id uuid,business_date date,source_kind text,sealed boolean) ON COMMIT DROP;
CREATE TEMP TABLE ff360_gl_period_qa_lines(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),entry_id uuid,account_id uuid,account_code_snapshot text,account_name_snapshot text,debit numeric,credit numeric) ON COMMIT DROP;
INSERT INTO pg_temp.ff360_gl_period_qa_entries VALUES
 ('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000011','2026-12-01','manual',true),
 ('00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000011','2026-12-02','reversal',true),
 ('00000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000012','2026-12-01','manual',true),
 ('00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000011','2026-12-03','manual',false),
 ('00000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-000000000012','2026-12-03','manual',true);
INSERT INTO pg_temp.ff360_gl_period_qa_lines(entry_id,account_id,account_code_snapshot,account_name_snapshot,debit,credit)
VALUES
 ('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000021','QA-A','QA asset',100.25,0),
 ('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000022','QA-B','QA counter',0,100.25),
 ('00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000021','QA-A','QA asset',0,100.25),
 ('00000000-0000-4000-8000-000000000002','00000000-0000-4000-8000-000000000022','QA-B','QA counter',100.25,0),
 ('00000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000021','QA-A','QA asset',50.10,0),
 ('00000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000022','QA-B','QA counter',0,50.10),
 ('00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000021','QA-A','QA asset',20,0),
 ('00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000022','QA-B','QA counter',0,20),
 ('00000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-000000000021','QA-A','QA asset',30,0),
 ('00000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-000000000022','QA-B','QA counter',0,29);
CREATE TEMP VIEW ff360_gl_period_qa_quality AS
SELECT e.id,e.branch_id,e.business_date,e.source_kind,e.sealed,count(l.id) AS line_count,coalesce(sum(l.debit),0) AS debit,coalesce(sum(l.credit),0) AS credit,
 coalesce(e.sealed AND count(l.id) BETWEEN 2 AND 100 AND count(l.id) FILTER(WHERE l.debit::text IN ('NaN','Infinity','-Infinity') OR l.credit::text IN ('NaN','Infinity','-Infinity') OR NOT ((l.debit>0 AND l.credit=0) OR (l.credit>0 AND l.debit=0)))=0 AND sum(l.debit)>0 AND sum(l.debit)=sum(l.credit),false) AS valid
FROM pg_temp.ff360_gl_period_qa_entries e LEFT JOIN pg_temp.ff360_gl_period_qa_lines l ON l.entry_id=e.id GROUP BY e.id,e.branch_id,e.business_date,e.source_kind,e.sealed;
DO $qa$
DECLARE r record;hits integer:=0;denied boolean:=false;
BEGIN
 IF (SELECT count(*) FROM pg_temp.ff360_gl_period_qa_quality WHERE valid)<>3 OR (SELECT count(*) FROM pg_temp.ff360_gl_period_qa_quality WHERE NOT valid)<>2 THEN RAISE EXCEPTION 'entry quality partition mismatch';END IF;hits:=hits+1;
 WITH scoped AS(SELECT * FROM pg_temp.ff360_gl_period_qa_quality WHERE branch_id='00000000-0000-4000-8000-000000000011' AND business_date='2026-12-01'), grouped AS(SELECT l.account_id,l.account_code_snapshot,l.account_name_snapshot,count(*) AS line_count,sum(l.debit) AS debit,sum(l.credit) AS credit,greatest(sum(l.debit)-sum(l.credit),0) AS net_debit,greatest(sum(l.credit)-sum(l.debit),0) AS net_credit
 FROM pg_temp.ff360_gl_period_qa_lines l JOIN scoped q ON q.id=l.entry_id
 GROUP BY l.account_id,l.account_code_snapshot,l.account_name_snapshot) SELECT count(*) groups,sum(debit) debit,sum(credit) credit,sum(net_debit) net_debit,sum(net_credit) net_credit INTO r FROM grouped;
 IF r.groups<>2 OR r.debit<>100.25 OR r.credit<>100.25 OR r.net_debit<>100.25 OR r.net_credit<>100.25 THEN RAISE EXCEPTION 'historical original movement excluded or branch leak';END IF;hits:=hits+1;
 WITH scoped AS(SELECT * FROM pg_temp.ff360_gl_period_qa_quality WHERE branch_id='00000000-0000-4000-8000-000000000011' AND business_date BETWEEN '2026-12-01' AND '2026-12-02'), grouped AS(SELECT l.account_id,l.account_code_snapshot,l.account_name_snapshot,count(*) AS line_count,sum(l.debit) AS debit,sum(l.credit) AS credit,greatest(sum(l.debit)-sum(l.credit),0) AS net_debit,greatest(sum(l.credit)-sum(l.debit),0) AS net_credit
 FROM pg_temp.ff360_gl_period_qa_lines l JOIN scoped q ON q.id=l.entry_id
 GROUP BY l.account_id,l.account_code_snapshot,l.account_name_snapshot) SELECT count(*) groups,sum(debit) debit,sum(credit) credit,sum(net_debit) net_debit,sum(net_credit) net_credit INTO r FROM grouped;
 IF r.groups<>2 OR r.debit<>200.50 OR r.credit<>200.50 OR r.net_debit<>0 OR r.net_credit<>0 THEN RAISE EXCEPTION 'exact reversal period net mismatch';END IF;hits:=hits+1;
 WITH scoped AS(SELECT * FROM pg_temp.ff360_gl_period_qa_quality WHERE business_date BETWEEN '2026-12-01' AND '2026-12-02'), grouped AS(SELECT l.account_id,l.account_code_snapshot,l.account_name_snapshot,count(*) AS line_count,sum(l.debit) AS debit,sum(l.credit) AS credit,greatest(sum(l.debit)-sum(l.credit),0) AS net_debit,greatest(sum(l.credit)-sum(l.debit),0) AS net_credit
 FROM pg_temp.ff360_gl_period_qa_lines l JOIN scoped q ON q.id=l.entry_id
 GROUP BY l.account_id,l.account_code_snapshot,l.account_name_snapshot) SELECT count(*) groups,sum(debit) debit,sum(credit) credit,sum(net_debit) net_debit,sum(net_credit) net_credit INTO r FROM grouped;
 IF r.groups<>2 OR r.debit<>250.60 OR r.credit<>250.60 OR r.net_debit<>50.10 OR r.net_credit<>50.10 THEN RAISE EXCEPTION 'global exact decimal movement mismatch';END IF;hits:=hits+1;
 IF (SELECT count(*) FROM pg_temp.ff360_gl_period_qa_quality WHERE business_date='2026-12-03' AND NOT valid)<>2 THEN RAISE EXCEPTION 'unsealed or imbalanced entry hidden';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM ff_private.ff360_gl_entry_movement_quality WHERE NOT valid) THEN RAISE EXCEPTION 'existing actual journal requires review before report release';END IF;hits:=hits+1;
 BEGIN PERFORM ff_private.ff360_gl_period_movements_dev(NULL,current_date,current_date);EXCEPTION WHEN insufficient_privilege THEN denied:=true;END;
 IF NOT denied THEN RAISE EXCEPTION 'unbound report accepted';END IF;hits:=hits+1;
 IF EXISTS(SELECT 1 FROM unnest(ARRAY['anon','authenticated','service_role']) x WHERE has_table_privilege(x,'ff_private.ff360_gl_entry_movement_quality','SELECT') OR has_function_privilege(x,'ff_private.ff360_gl_period_movements_dev(uuid,date,date)','EXECUTE')) THEN RAISE EXCEPTION 'unexpected client grant';END IF;hits:=hits+1;
 IF hits<>8 THEN RAISE EXCEPTION 'QA count mismatch';END IF;
END $qa$;
DROP VIEW pg_temp.ff360_gl_period_qa_quality;

