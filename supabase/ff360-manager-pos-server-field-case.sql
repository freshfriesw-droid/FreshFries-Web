-- F7/F12: definition only, independently tracks real authenticated server preview.
-- Preserve prior test runs, historical definitions, permissions and commercial gates.
DO $catalog$
DECLARE
 wanted jsonb := $case${
  "sort_order": 359,
  "category_key": "ff360_pos",
  "test_key": "ff360_pos_manager_server_preview",
  "category_name": "نقطة البيع الداخلية",
  "title": "قبول المعاينة الخادمية من حساب المدير العام",
  "expected": "من جلسة المدير العام الفعلية وفي كل فرع تشغيلي: اختيار أصناف وإضافات من المنيو الرسمي ومطابقة الهوية والسعر والكمية والإجمالي الخادمي؛ اختبار توزيع النقد والمحفظة والبنك ودقة الكسور ورفض التجاوز والسعر المخالف. إثبات رفض غير المخول ورفض المعاينة بعد تبديل الجلسة أو الفرع أو يوم العمل أو تعديل المسودة، وعدم إنشاء مسودة محفوظة أو فاتورة أو تحصيل أو قيد أو تفعيل بوابة. استخدام بيانات اختبار دون معاملات حقيقية.",
  "priority": "critical",
  "active": true
}$case$::jsonb;
BEGIN
 LOCK TABLE public.ff47_test_catalog IN SHARE ROW EXCLUSIVE MODE;
 IF (SELECT count(*) FROM public.ff47_test_catalog WHERE test_key='manager_signoff' AND sort_order=380 AND active)<>1 THEN
   RAISE EXCEPTION 'unexpected manager signoff baseline';
 END IF;
 IF EXISTS (SELECT 1 FROM public.ff47_test_catalog WHERE sort_order=(wanted->>'sort_order')::integer AND test_key<>wanted->>'test_key') THEN
   RAISE EXCEPTION 'field case sort order collision';
 END IF;
 INSERT INTO public.ff47_test_catalog(sort_order,category_key,test_key,category_name,title,expected,priority,active)
 SELECT sort_order,category_key,test_key,category_name,title,expected,priority,active
 FROM jsonb_to_record(wanted) AS w(sort_order integer,category_key text,test_key text,category_name text,title text,expected text,priority text,active boolean)
 ON CONFLICT(test_key) DO NOTHING;
 IF NOT EXISTS (SELECT 1 FROM public.ff47_test_catalog a
  JOIN jsonb_to_record(wanted) AS w(sort_order integer,category_key text,test_key text,category_name text,title text,expected text,priority text,active boolean) USING(test_key)
  WHERE ROW(a.sort_order,a.category_key,a.category_name,a.title,a.expected,a.priority,a.active)
  IS NOT DISTINCT FROM ROW(w.sort_order,w.category_key,w.category_name,w.title,w.expected,w.priority,w.active)) THEN
   RAISE EXCEPTION 'field case mismatch; existing definition preserved';
 END IF;
 IF EXISTS(SELECT 1 FROM public.ff47_test_catalog WHERE active AND sort_order>=380 AND test_key<>'manager_signoff') THEN
   RAISE EXCEPTION 'manager signoff must remain last';
 END IF;
END $catalog$;
