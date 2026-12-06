-- F3/F9/F12: register acceptance definitions only, not results.
DO $catalog$
DECLARE wanted jsonb:=$cases$[
  {
    "sort_order": 356,
    "category_key": "ff360_branch",
    "test_key": "ff360_branch_manifest_manager_scope",
    "category_name": "الإدارة المركزية للفروع",
    "title": "قبول النطاق الديناميكي للمدير العام",
    "expected": "بحساب المدير العام الفعلي وعلى الهاتف والكمبيوتر: مطابقة جميع الفروع المعتمدة والمرشح الفردي مع المرجع الخادمي؛ تحقق من الأعداد والإجماليات والتقارير والإيصالات ومعاينات المخازن والأرصدة والطلبات والحجوزات حسب الفرع. اختبر اختفاء البيانات والخيارات عند انقطاع الاتصال أو انتهاء صلاحية اللقطة أو تغيير الفرع. لا تضف فرعًا فعليًا ولا تغيّر الصلاحيات أو تسجل أي حركة أو ترحيل. اختبر التوسع الافتراضي في بيئة اختبار معزولة فقط.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 357,
    "category_key": "ff360_branch",
    "test_key": "ff360_branch_manager_duty_session",
    "category_name": "الإدارة المركزية للفروع",
    "title": "قبول لوحة مسؤول الفرع وصلاحية الجلسة",
    "expected": "بحساب كاشير مكلف بمسؤولية الفرع وفق الاعتماد الفعلي: تحقق من مؤشرات الفرع المكلف به فقط، ورفض حساب غير مكلف وعدم عرض بيانات الفروع الأخرى. تحقق من الخروج وإلغاء الجلسة وإخفاء اللوحة بعد فقدان الصلاحية أو الاتصال. لا تعدل تكليفًا أو صلاحية لموظف حقيقي لأغراض الاختبار؛ استخدم حسابًا اختباريًا معزولًا عند الحاجة. لا تنفذ معاملات فعلية.",
    "priority": "critical",
    "active": true
  }
]$cases$::jsonb;
BEGIN
 LOCK TABLE public.ff47_test_catalog IN SHARE ROW EXCLUSIVE MODE;
 IF (SELECT count(*) FROM public.ff47_test_catalog WHERE test_key='manager_signoff' AND sort_order=380 AND active)<>1 THEN RAISE EXCEPTION 'unexpected signoff baseline';END IF;
 IF EXISTS(SELECT 1 FROM public.ff47_test_catalog a JOIN jsonb_to_recordset(wanted) w(sort_order int,test_key text) USING(sort_order) WHERE a.test_key<>w.test_key) THEN RAISE EXCEPTION 'sort collision';END IF;
 INSERT INTO public.ff47_test_catalog(sort_order,category_key,test_key,category_name,title,expected,priority,active)
 SELECT sort_order,category_key,test_key,category_name,title,expected,priority,active
 FROM jsonb_to_recordset(wanted) w(sort_order int,category_key text,test_key text,category_name text,title text,expected text,priority text,active boolean)
 ON CONFLICT(test_key) DO NOTHING;
 IF (SELECT count(*) FROM public.ff47_test_catalog a JOIN jsonb_to_recordset(wanted) w(sort_order int,category_key text,test_key text,category_name text,title text,expected text,priority text,active boolean) USING(test_key)
 WHERE ROW(a.sort_order,a.category_key,a.category_name,a.title,a.expected,a.priority,a.active) IS NOT DISTINCT FROM ROW(w.sort_order,w.category_key,w.category_name,w.title,w.expected,w.priority,w.active))<>jsonb_array_length(wanted) THEN RAISE EXCEPTION 'definition mismatch';END IF;
 IF EXISTS(SELECT 1 FROM public.ff47_test_catalog WHERE active AND sort_order>=380 AND test_key<>'manager_signoff') THEN RAISE EXCEPTION 'signoff order changed';END IF;
END $catalog$;
