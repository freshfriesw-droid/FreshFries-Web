BEGIN;
DO $guard$
DECLARE p record;d text;patched text;old_q text:='SELECT count(*) INTO n FROM ff_private.ff360_cashbox_shifts s WHERE s.branch_id=desk.branch_id AND s.desk_code=desk.code AND s.cashier_id=auth.uid() AND s.business_date=day AND s.state=''open'' AND s.environment=''development'';';
BEGIN
 SELECT pg_get_functiondef(oid) AS def,proacl,proowner,provolatile,prosecdef,proconfig INTO p FROM pg_proc WHERE oid='ff_private.ff360_cashier_pos_readiness()'::regprocedure;
 d:=p.def;
 IF md5(d)<>'f141fed7d8da570737c514378e2552c7' THEN RAISE EXCEPTION 'cashier readiness baseline changed';END IF;
 IF (length(d)-length(replace(d,old_q,'')))/length(old_q)<>1 OR (length(d)-length(replace(d,'desk record; n bigint;','')))/length('desk record; n bigint;')<>1 THEN RAISE EXCEPTION 'readiness anchor mismatch';END IF;
 patched:=replace(replace(replace(d,'desk record; n bigint;','desk record; n bigint; related bigint;'),old_q,$q$SELECT count(*) FILTER(WHERE s.branch_id=desk.branch_id AND s.desk_code=desk.code AND s.cashier_id=auth.uid() AND s.business_date=day AND s.environment='development'),count(*) INTO n,related FROM ff_private.ff360_cashbox_shifts s WHERE s.state='open' AND (s.desk_code=desk.code OR s.cashier_id=auth.uid());$q$),'CASE WHEN n=0 THEN ''not_open'' WHEN n=1 THEN ''open'' ELSE ''review_required'' END',$e$CASE WHEN related=0 THEN 'not_open' WHEN related=1 AND n=1 THEN 'open' ELSE 'review_required' END$e$);
 IF patched=d OR position($e$CASE WHEN related=0 THEN 'not_open' WHEN related=1 AND n=1 THEN 'open' ELSE 'review_required' END$e$ in patched)=0 THEN RAISE EXCEPTION 'classification patch mismatch';END IF;
 EXECUTE patched;
 IF NOT EXISTS(SELECT FROM pg_proc t WHERE t.oid='ff_private.ff360_cashier_pos_readiness()'::regprocedure AND ROW(t.proacl,t.proowner,t.provolatile,t.prosecdef,t.proconfig) IS NOT DISTINCT FROM ROW(p.proacl,p.proowner,p.provolatile,p.prosecdef,p.proconfig)) THEN RAISE EXCEPTION 'readiness routine attributes changed';END IF;
END $guard$;
COMMIT;
