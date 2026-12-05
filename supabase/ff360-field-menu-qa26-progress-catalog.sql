-- F2/F4/F5/F11/F12 field acceptance catalog extension; definitions only.
-- No test result, prior run snapshot, transaction, grant or commercial gate is changed.
DO $catalog$
DECLARE
 wanted jsonb := $cases$[
  {
    "sort_order": 374,
    "category_key": "ff360_menu",
    "test_key": "ff360_menu_catalog_authority",
    "category_name": "المنيو والمزامنة",
    "title": "مطابقة المنيو المعتمد والعروض وخيارات الخبز",
    "expected": "اختبار بأدوار وفروع مصرح بها: مطابقة الأصناف والرموز والأسعار والتوفر مع المرجع المعتمد؛ عدم ظهور العروض التاريخية أو الخيارات المكررة؛ حفظ التاريخ والسعر الأصلي، والتحقق من انتهاء العروض المؤقتة ومنع إعادة التفعيل خارج الاعتماد، وعزل التغييرات عن المنيو العام غير المعتمد.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 375,
    "category_key": "ff360_menu",
    "test_key": "ff360_burger_quantity_qa26",
    "category_name": "المنيو والمزامنة",
    "title": "QA-26 — تدرج كمية البرجر والرجوع",
    "expected": "اختبار الضغط على بطاقة البرجر 1→2→3 والرجوع 3→2، والملاحظة والسعر في وضعين وثلاثة أجهزة؛ إثبات تطابق النتيجة مع قاعدة البيانات دون تكرار، مع المحافظة على فصل نوعي الخبز والإضافات المعتمدة.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 376,
    "category_key": "ff360_release",
    "test_key": "ff360_progress_manager_scope",
    "category_name": "القبول المؤسسي",
    "title": "القبول الفعلي للوحة تقدم المدير العام",
    "expected": "من جلسة المدير العام الحقيقية: تطابق المعايير والأدلة وتوقيت اللقطة مع المرجع، وضوح الجزئي والمفتوح والمتعذر، وحجب اللوحة عند تحديد نطاق فرع ومن الأدوار غير المخولة؛ عدم اعتبار القبول البرمجي قبولًا ميدانيًا أو إطلاقًا تجاريًا.",
    "priority": "critical",
    "active": true
  }
]$cases$::jsonb;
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
