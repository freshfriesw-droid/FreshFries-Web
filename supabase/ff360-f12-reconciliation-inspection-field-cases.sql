-- F7/F8/F9/F11/F12: measurable field cases derived from approved plan and D145/D162.
-- Definitions only: preserve existing catalog, snapshots, results, permissions and gates.
DO $catalog$
DECLARE
 wanted jsonb := $cases$[
  {
    "sort_order": 331,
    "category_key": "ff360_reports",
    "test_key": "ff360_f11_inspection_preview_summary",
    "category_name": "التقارير والرقابة",
    "title": "D145 — معاينة درجات التفتيش وتصدير الملخص",
    "expected": "من جلسة المدير العام المصرح بها في الفروع الثلاثة وبمدخلات اصطناعية: طابق محاور البند 308 العشرة وحدودها وتصنيف 100 درجة؛ الفراغ غير مراجع، والمخالفة الحرجة لسلامة الغذاء تمنع الاجتياز مهما كانت الدرجة. طابق CSV/XLSX/PDF بعد إعادة التحقق من الفرع والجلسة، ورفض التصدير عند تغير المدخل أو المصدر، وحجب تفاصيل المخالفة والمعرفات الشخصية. لا يعتبر هذا اختبار البنود الـ35 غير المطابقة لبصمة المرفق 54 أو نزولًا أو اعتمادًا ميدانيًا أو تسجيل مخالفة.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 332,
    "category_key": "ff360_cashbox",
    "test_key": "ff360_f7_driver_custody_reconcile",
    "category_name": "الصناديق والعهد",
    "title": "مطابقة تسوية الموصل ومسودة تسليم العهدة",
    "expected": "في بيئة معزولة وحسابات مصرح بها: طابق الطلبات المسلمة يومًا تقويميًا بتوقيت صنعاء مع الفواتير والتحصيل والمرتجعات والإضافات؛ لا تستنتج استلام الموصل النقد من تحصيل نقطة البيع. تحقق من رفض الفرع واليوم والاستجابة الجزئية المتعارضة، واختيار الوردية والنقطة، ومطابقة النقد المصرح والمعدود والفرق، واسترجاع نفس الطلب عند فقد الرد وتصحيح المسودة دون إتلاف تاريخها. لا اعتماد تسليم أو سند أو تحصيل أو ترحيل فعلي.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 333,
    "category_key": "ff360_inventory",
    "test_key": "ff360_f8_recipe_cost_evidence",
    "category_name": "المخزون والمشتريات",
    "title": "معاينة الوصفة ومصدر دليل التكلفة",
    "expected": "ببيانات اختبار معزولة ومراجع معتمدة: طابق إصدار الصنف ومسودة الوصفة وإصدارات المواد ووحداتها والكمية النظرية مع الناتج المحدد؛ لا تفترض معاملات تحويل أو سعرًا أو تكلفة مفقودة. اختر دليل استلام متحققًا ضمن الفرع والفترة وأثبت دقة تقدير السطر والإجمالي، وحجب التكلفة عند غياب المطابقة أو الدليل أو البوابة، ومنع تصدير مرجع تغيرت نسخته أو نطاقه. لا تقييم مخزون أو اعتماد وصفة أو ربحية فعلية أو خصم مخزني.",
    "priority": "critical",
    "active": true
  },
  {
    "sort_order": 334,
    "category_key": "ff360_hr",
    "test_key": "ff360_f9_leave_month_scope",
    "category_name": "الموارد البشرية",
    "title": "مرجع الإجازات والبدلاء ومراجعة الشهر",
    "expected": "من حساب المدير العام المخول وبموظفين اصطناعيين: طابق هوية الموظف والفرع ومرجع الإجازة والبديل والتاريخ مع المصدر؛ ميّز أيام الشهر المنقضية عن التي لم يحن موعدها وعن غياب الأدلة، وارفض الاستجابة غير المطابقة للإصدار أو الفرع. تحقق من التقارير والتصدير بعد إعادة التحقق وتغيير الجلسة أو النطاق. لا اعتماد إجازة أو غياب أو راتب أو خصم أو ترحيل.",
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
