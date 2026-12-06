-- D129-D131 field acceptance definitions only. Preserve all prior definitions and runs.
DO $catalog$
DECLARE
 wanted jsonb := $cases$[
  {
    "sort_order": 351,
    "category_key": "ff360_sync",
    "test_key": "ff360_d129_atomic_outcome_retry",
    "category_name": "المزامنة المؤسسية",
    "title": "D129 — نتيجة المعاملة قبل إعادة المحاولة",
    "expected": "بحسابات اختبار مصرح بها وعلى جهازين: قطع الاتصال بعد إرسال طلب ذري تجريبي وقبل استلام الرد؛ التحقق من النتيجة لدى الخادم قبل إعادة الإرسال بنفس هوية الطلب، ثم إثبات أثر واحد فقط. اختبار النتيجة غير المؤكدة، والتعارض، واستعادة الاتصال، وتغير الجلسة والفرع؛ لا تظهر رسالة نجاح قبل التأكيد ولا يُنشأ طلب أو تحصيل مكرر.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 352,
    "category_key": "ff360_sync",
    "test_key": "ff360_d129_queue_health_scope",
    "category_name": "المزامنة المؤسسية",
    "title": "D129 — صحة طابور المزامنة والتقرير الرقابي",
    "expected": "بحساب المدير العام الفعلي: مطابقة أعداد المعلق والمتأخر والنجاح والفشل وزمن التنفيذ وآخر 24 ساعة مع المصدر الخادمي، ومطابقة التصدير؛ إخفاء القيم عند غياب العقد أو عدم اتساقه لا عرض صفر زائف. اختبار رفض غير المخول وعزل الفروع. محاكاة الفشل وإعادة المحاولة في بيئة معزولة فقط دون تعديل الطابور الفعلي أو تفعيل وجهة خارجية.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 353,
    "category_key": "ff360_devices",
    "test_key": "ff360_d130_device_platform_acceptance",
    "category_name": "الأجهزة والتوافق",
    "title": "D130 — توافق الأجهزة وأنظمة التشغيل والأدوار",
    "expected": "حصر الأجهزة الموجودة لكل فرع ودور واختبار وظائفه المصرح بها على الأجهزة الفعلية المتوفرة: Windows وAndroid وiOS/iPadOS وmacOS وLinux وفق التوفر والتوافق؛ الهاتف والكمبيوتر واللوحي، PWA، العربية وRTL والنهاري والليلي والتنقل باللمس والإشعارات وفق الأذونات. سجل النظام والمتصفح والإصدار والفرع والدور والنتيجة لكل جهاز؛ لا تعتبر المحاكاة قبولًا فعليًا ولا تعتمد دعم جهاز لم يُختبر أو شراء أجهزة.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 354,
    "category_key": "ff360_devices",
    "test_key": "ff360_d130_print_failure_peripherals",
    "category_name": "الأجهزة والتوافق",
    "title": "D130 — فشل الطباعة والملحقات المتوافقة",
    "expected": "في بيئة اختبار مصرح بها: اختبار الطابعات المتوفرة واتصالاتها المعتمدة، وإعادة طباعة المستند نفسه عند فصل الطابعة أو فشل الاتصال دون إعادة إصدار الفاتورة أو التحصيل. تحقق من قارئ الباركود وQR ودرج النقد وشاشة المطبخ حيث تتوفر وتُعتمد، ومن عزل الإعدادات حسب الجهاز والفرع؛ لا شراء أو تفعيل ملحق غير معتمد.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 355,
    "category_key": "ff360_release",
    "test_key": "ff360_d131_independent_operation",
    "category_name": "القبول المؤسسي",
    "title": "D131 — استقلالية التشغيل واستمرارية الخدمات",
    "expected": "نفّذ الوظائف الأساسية من النظام المنشور بحسابات اختبار مصرح بها دون استخدام ChatGPT أو مساعد ذكاء اصطناعي: دخول، طلبات، إسناد، إدارة المعرفة والتقارير والتنبيهات والصلاحيات ضمن نطاق كل دور. اختبر المعاينات والمالية والمخزون وفق البوابات المغلقة؛ لا ترحيل حقيقي. اختبر تعطل تكامل خارجي في بيئة معزولة أو بواسطة سيناريو مدعوم؛ يستمر غير المتأثر ويظهر سبب تعطل المتأثر. وثّق حدود التبعيات والاستعادة؛ لا تعطيل خدمة فعلية أو تفعيل خدمة مدفوعة.",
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
