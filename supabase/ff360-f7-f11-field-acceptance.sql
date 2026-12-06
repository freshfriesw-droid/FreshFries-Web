-- F7/F11 field acceptance definitions only. Preserve all prior definitions and runs.
DO $catalog$
DECLARE
 wanted jsonb := $cases$[
  {
    "sort_order": 341,
    "category_key": "ff360_pos",
    "test_key": "ff360_pos_cashier_server_preview",
    "category_name": "نقطة البيع الداخلية",
    "title": "قبول التحقق الخادمي للكاشير والوردية المتعارضة",
    "expected": "من حسابات كاشير اختبارية مصرح بها لكل نقطة بيع وفرع: طابق المعاينة الخادمية مع الأصناف والدفع المختلط والهوية والوجهة ويوم العمل، ورفض تغير السعر أو انتهاء الجلسة أو تعديل الدفع أثناء الطلب. تحقق من تصنيف الوردية السابقة أو النقطة المشغولة بأنها تتطلب المراجعة باستخدام بيانات معزولة فقط. لا تفتح وردية حقيقية ولا تحفظ مسودة أو تصدر فاتورة أو تحصّل.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 342,
    "category_key": "ff360_reports",
    "test_key": "ff360_f11_operational_metric_export_scope",
    "category_name": "التقارير والرقابة",
    "title": "مطابقة مؤشرات الإسناد والتصدير بعد تغير الصلاحية",
    "expected": "من الأدوار والفروع المصرح بها وببيانات اختبار معزولة: طابق عدد المنتظرين للإسناد وفصلهم عن قيد التنفيذ، وزمن الإنشاء للتسليم مقابل الإسناد للتسليم. تحقق من عدم عرض القيمة المحجوبة أو غياب العينة بصفر، ومن مسح التقرير بعد تغيير النطاق أو الجلسة، وإعادة التحقق قبل CSV والطباعة والمشاركة ومنع تصدير محتوى غير مخول. لا معاملات أو مشاركة خارجية فعلية.",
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
