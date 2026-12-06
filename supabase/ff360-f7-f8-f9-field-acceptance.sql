-- F7/F8/F9 field acceptance definitions only. Preserve all prior definitions and runs.
DO $catalog$
DECLARE
 wanted jsonb := $cases$[
  {
    "sort_order": 343,
    "category_key": "ff360_security",
    "test_key": "ff360_f7_f8_independent_gate_session",
    "category_name": "الأمان والقبول",
    "title": "استقلال بوابات المعاملات وإبطال الجلسة أثناء الحفظ",
    "expected": "داخل قاعدة اختبار مستقلة ببيانات اصطناعية فقط: تحقق من رفض الفوترة والتحصيل والصناديق والقيود والعكس وسداد المورد والجرد والمشتريات عند إغلاق البوابة المختصة، ومن استقلال بوابة المخزون عن المالية والمحاسبة. اختبر إبطال جلسة المدير أثناء قفل الطلب وإعادة المحاولة وتغير عضوية الفرع؛ طابق عدم زيادة السجلات أو الأرصدة عند الرفض. اختبار السماح في البيئة المعزولة فقط؛ لا فتح لأي بوابة في قاعدة التشغيل ولا ترحيل فعلي.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 344,
    "category_key": "ff360_hr",
    "test_key": "ff360_f9_attendance_review_revision_session",
    "category_name": "الموارد البشرية",
    "title": "مراجعة الحضور المتعاقبة وإبطال الجلسة",
    "expected": "بموظف اصطناعي مرتبط بفرع معتمد في قاعدة اختبار مستقلة: سجل مراجعة يوم واحد، أعد نفس الطلب وتحقق من نفس المرجع، ارفض اختلاف الحمولة أو الفرع أو تصحيح مراجعة مستبدلة، واعتمد تصحيحًا متسلسلًا يحفظ التاريخ. أبطل الجلسة أثناء انتظار قفل الطلب ثم تحقق من عدم حفظ مراجعة جديدة، وأعد الاختبار بجلسة صالحة. لا اعتماد حضور أو رواتب أو خصومات فعلية ولا نشر بيانات موظف حقيقي.",
    "priority": "critical",
    "active": true
  }
]$cases$::jsonb;
 before_runs text;before_cases text;before_catalog text;
BEGIN
 LOCK TABLE public.ff47_test_catalog IN SHARE ROW EXCLUSIVE MODE;
 IF (SELECT count(*) FROM public.ff47_test_catalog WHERE test_key='manager_signoff' AND sort_order=380 AND active)<>1 THEN
   RAISE EXCEPTION 'unexpected manager signoff baseline';
 END IF;
 IF EXISTS (
   SELECT 1 FROM public.ff47_test_catalog a
   JOIN jsonb_to_recordset(wanted) AS w(sort_order integer,test_key text) ON a.sort_order=w.sort_order
   WHERE a.test_key<>w.test_key
 ) THEN RAISE EXCEPTION 'field case sort order collision'; END IF;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id)::text,'[]')) INTO before_runs FROM public.ff47_test_runs a;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.run_id,a.test_key)::text,'[]')) INTO before_cases FROM public.ff47_test_run_cases a;
 SELECT md5(coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.test_key)::text,'[]')) INTO before_catalog FROM public.ff47_test_catalog a WHERE NOT EXISTS(SELECT 1 FROM jsonb_to_recordset(wanted) w(test_key text) WHERE w.test_key=a.test_key);
 INSERT INTO public.ff47_test_catalog(sort_order,category_key,test_key,category_name,title,expected,priority,active)
 SELECT sort_order,category_key,test_key,category_name,title,expected,priority,active
 FROM jsonb_to_recordset(wanted) AS w(sort_order integer,category_key text,test_key text,category_name text,title text,expected text,priority text,active boolean)
 ON CONFLICT(test_key) DO NOTHING;
 IF EXISTS (
   SELECT 1 FROM jsonb_to_recordset(wanted) AS w(sort_order integer,category_key text,test_key text,category_name text,title text,expected text,priority text,active boolean)
   LEFT JOIN public.ff47_test_catalog a USING(test_key)
   WHERE a.test_key IS NULL OR ROW(a.sort_order,a.category_key,a.category_name,a.title,a.expected,a.priority,a.active)
   IS DISTINCT FROM ROW(w.sort_order,w.category_key,w.category_name,w.title,w.expected,w.priority,w.active)
 ) THEN RAISE EXCEPTION 'field case mismatch; existing definitions preserved'; END IF;
 IF EXISTS(SELECT 1 FROM public.ff47_test_catalog WHERE active AND sort_order>=380 AND test_key<>'manager_signoff') THEN
   RAISE EXCEPTION 'manager signoff must remain last';
 END IF;
 IF before_runs IS DISTINCT FROM (SELECT md5(coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.id)::text,'[]')) FROM public.ff47_test_runs a)
 OR before_cases IS DISTINCT FROM (SELECT md5(coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.run_id,a.test_key)::text,'[]')) FROM public.ff47_test_run_cases a)
 OR before_catalog IS DISTINCT FROM (SELECT md5(coalesce(jsonb_agg(to_jsonb(a) ORDER BY a.test_key)::text,'[]')) FROM public.ff47_test_catalog a WHERE NOT EXISTS(SELECT 1 FROM jsonb_to_recordset(wanted) w(test_key text) WHERE w.test_key=a.test_key))
 THEN RAISE EXCEPTION 'prior acceptance evidence changed'; END IF;
END $catalog$;
