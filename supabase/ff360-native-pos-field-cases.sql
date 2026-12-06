-- F7/F12 native POS field acceptance catalog extension; definitions only.
-- No test result, prior run snapshot, transaction, grant or commercial gate is changed.
DO $catalog$
DECLARE
 wanted jsonb := $cases$[
  {
    "sort_order": 377,
    "category_key": "ff360_pos",
    "test_key": "ff360_pos_cashier_readiness_scope",
    "category_name": "نقطة البيع الداخلية",
    "title": "جاهزية الكاشير والوردية وعزل الوجهة",
    "expected": "من حساب كاشير فعلي معيّن في كل فرع وبجهاز مصرح: تحقق من مطابقة الوجهة والفرع وحالة الوردية (غير مفتوحة، مفتوحة تطويريًا، متعارضة، غير متاحة)، ورفض البيانات القديمة أو غير المطابقة؛ لا منح صلاحية إصدار فاتورة أو تفعيل مالي من مؤشر الجاهزية.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 378,
    "category_key": "ff360_pos",
    "test_key": "ff360_pos_local_draft_payment_preview",
    "category_name": "نقطة البيع الداخلية",
    "title": "المسودة المحلية ومعاينة الدفع المختلط",
    "expected": "اختيار فعلي من المنيو المعتمد، وجبة بإضافة مرتبطة وخبز مستقل؛ مطابقة الهوية والكمية والسعر والإجمالي. اختبار توزيع النقد والمحفظة والبنك والدقة ومنع المبلغ الزائد، ومسح المعاينة عند تغيير الجلسة والوجهة ويوم العمل. لا إصدار أو تحصيل أو قيد من المعاينة.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 379,
    "category_key": "ff360_release",
    "test_key": "ff360_live_session_revocation_scope",
    "category_name": "القبول المؤسسي",
    "title": "التحقق الفعلي من إلغاء الجلسة وعزل الأدوار",
    "expected": "بحسابات اختبار معتمدة وأجهزة فعلية: إلغاء جلسة أو تعليق حساب، ثم التحقق من رفض الطلبات والمؤشرات والتجميع والكتالوج وجاهزية الكاشير، وحجب البيانات القديمة بعد إعادة الدخول وتبديل الدور أو الفرع. إثبات عدم تعديل معاملة أو توسيع صلاحية، وعدم استخدام هوية موظف حقيقي للاختبار دون تفويض.",
    "priority": "critical",
    "active": true
  }
]
$cases$::jsonb;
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
END $catalog$;
