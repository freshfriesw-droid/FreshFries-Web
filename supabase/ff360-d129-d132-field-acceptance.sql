-- D129/D132 additional field acceptance definitions only. Preserve all prior definitions and runs.
DO $catalog$
DECLARE
 wanted jsonb := $cases$[
  {
    "sort_order": 345,
    "category_key": "ff360_security",
    "test_key": "ff360_d129_inflight_session_revocation",
    "category_name": "الأمان والمزامنة",
    "title": "D129 — إلغاء الجلسة أثناء سير المعاملة",
    "expected": "باستخدام حسابات وأجهزة اختبار معزولة: أبطل الجلسة أثناء انتظار عرض التوصيل أو اعتماد تعديل الطلب أو الإضافة أو نقل الموصل أو تسجيل الحضور. تحقق من رفض الاستدعاء المتأخر وعدم تغيير الحالة أو إنشاء سجل تدقيق أو مرجع فاتورة مكرر؛ ثم استعد بجلسة صحيحة وفق صلاحية الدور والتسلسل. لا إسناد فعلي أو تحصيل أو ترحيل.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 346,
    "category_key": "ff360_security",
    "test_key": "ff360_d129_customer_case_privacy",
    "category_name": "الأمان وخصوصية البيانات",
    "title": "D129 — حماية بيانات العملاء والتظلمات بعد إلغاء الجلسة",
    "expected": "بيانات اصطناعية فقط: اختبر الدليل وسجل العميل وملاحظاته وتعديل بيانات الطلب والشكاوى والتظلمات عند إلغاء الجلسة وتبديل الدور أو الفرع. امنع قراءة التظلم والتعليق عليه من غير صاحبه والمدير، وحافظ على صلاحيات الكاشير المحددة. اختبر تعديل البيانات والإشعار في بيئة معزولة لا ترسل لأي عميل أو موصل حقيقي.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 347,
    "category_key": "ff360_integrations",
    "test_key": "ff360_d132_service_reference_scope",
    "category_name": "التكاملات الخارجية",
    "title": "D132 — مرجع الخدمات وحالة الربط الفعلية",
    "expected": "من جلسة المدير العام الفعلية: طابق 28 خدمة في التصنيفات الثلاثة و12 وجهة موجودة مع القرار 132، ومستويات الصلاحية الستة كتوصيف لا منح. تحقق من عدم عرض المرجع بوصفه إثبات اتصال أو تفعيل، ومن حجبه عن الفرع والأدوار غير المخولة، وحجب بيانات الخزائن والرموز والأسرار. لا تفعّل خدمة أو تغير أي صلاحية.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 348,
    "category_key": "ff360_integrations",
    "test_key": "ff360_d132_external_action_approval",
    "category_name": "التكاملات الخارجية",
    "title": "D132 — اعتماد العملية الخارجية والتحقق المستقل",
    "expected": "في بيئة اختبار معزولة وبمحول اختبار معتمد فقط: فصل إعداد التعديل عن التنفيذ؛ رفض الوجهة أو الحقول أو النسخة أو الفرع أو الصلاحية غير المعتمدة؛ تحقق من هوية العملية ومنع التكرار واستعادة الفشل الجزئي والتحقق من النتيجة لكل وجهة. لا كتابة خارجية فعلية أو إنفاق أو نقل محتوى مقيد أو تفعيل خدمة؛ وثّق عدم اختبار المحول الحقيقي إن لم يتوفر.",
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
