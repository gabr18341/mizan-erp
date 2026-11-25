# TRD 06 — الاختبار، CI، والنشر

> **[قرار تقني]** = للمراجعة.

## 1. هرم الاختبارات

| المستوى | الأداة | ما يُختبر | متى |
|---|---|---|---|
| قاعدة البيانات | pgTAP (`supabase test db`) | RLS لكل جدول، كل RPC (نجاح، رفض، ذرية)، القيود المحاسبية، الأرصدة، المزامنة | كل commit |
| الوحدة | Vitest | `lib/money`، باركود الميزان، حساب الفاتورة، رقم الهاتف، تحويل Excel، منطق الطابور | كل commit |
| التكامل/E2E | Playwright | المسارات الأساسية لكل دور، POS بدون اتصال (`context.setOffline(true)`) | كل Pull Request |
| المراجعة البصرية | لقطات Playwright + مراجعة يدوية للواجهة | الشاشات المتغيرة | كل Pull Request |

## 2. اختبارات قاعدة البيانات الإلزامية

1. **العزل**: لكل جدول في `public`: مستخدم شركة A لا يرى صفوف B؛ `anon` لا يرى شيئاً؛ `authenticated` لا يستطيع insert/update/delete مباشرة.
2. **الفروع**: كاشير فرع 1 لا يرى مستندات فرع 2.
3. **الأذونات**: كل RPC تُستدعى بدور لا يملك الإذن ⇒ `INSUFFICIENT_PERMISSION`.
4. **الاشتراك**: شركة `read_only` ⇒ كل RPC كتابة ترفض.
5. **الثوابت المحاسبية** (تُشغّل بعد كل سيناريو):
   - كل قيد متوازن.
   - رصيد حساب المخزون = مجموع `stock_balances × avg_cost` (ضمن هامش التقريب).
   - `stock_balances.qty` = مجموع `stock_moves.qty` لكل (مخزن، صنف، تشغيلة).
   - رصيد كل عميل/مورد في الأستاذ = كشف حسابه.
6. **السيناريوهات**: كل معيار قبول في PRD 01–07 يقابله اختبار.
7. **الفهارس**: لا مفتاح أجنبي بلا فهرس؛ كل جدول عليه RLS مفعّل وforced.
8. **الأمان**: كل دالة `security definer` لها `search_path` محدد؛ لا دالة في `private` قابلة للتنفيذ من `authenticated`.

بيانات الاختبار: دوال `tests.create_company_fixture()` في مخطط `tests` (يُنشأ في بيئة الاختبار فقط).

## 3. سير العمل في Git [قرار تقني]

- الفرع الرئيسي `main` محمي: لا دفع مباشر؛ دمج عبر Pull Request فقط بعد نجاح CI **وموافقة المالك**.
- فرع لكل مهمة: `feat/<module>-<short>`, `fix/...`.
- رسائل commit: `type(scope): وصف` (Conventional Commits).
- كل PR يتضمن: ما تغيّر، migrations المضافة، لقطات الواجهة، نتائج الاختبارات، أثر على تواقيع RPC (يجب أن يكون «لا تغيير» أو `_v2`).

## 4. CI (GitHub Actions) [قرار تقني]

```
on: pull_request
jobs:
  lint-typecheck:   pnpm lint && pnpm typecheck   (يشمل eslint-plugin-boundaries لحدود الطبقات — TRD 08)
  unit:             pnpm test
  db:               supabase start → supabase db reset → supabase test db
                    → فحوص TRD 07: RLS مفعّل وforced، لا سياسات anon، كل RPC تبدأ بـ authorize،
                      views بـ security_invoker، كل مفتاح أجنبي مفهرس، فهارس company_id،
                      اختبارات تحديد المعدل (429)
  types-drift:      supabase gen types → يفشل إذا اختلفت عن types/database.ts المرفوعة
  rpc-signatures:   يقارن تواقيع دوال public مع main؛ يفشل عند تغيير/حذف توقيع قائم
  e2e:              supabase start + next build + playwright
  bundle-size:      يفشل إذا تجاوزت صفحات التاجر الميزانية
```

## 5. Migrations
- تُنشأ بـ `supabase migration new <module>_<desc>`؛ لا تعديل لـ migration بعد دمجها.
- كل migration قابلة للتطبيق على قاعدة فارغة وعلى الإنتاج (idempotent حيث يلزم، مثل كتل `do $$` للقيود).
- البيانات المرجعية الثابتة (الأدوار، الأذونات، قوالب دليل الحسابات) في migrations، لا في `seed.sql`.
- `seed.sql` للتطوير فقط: شركة تجريبية بثلاثة فروع، 200 صنف، عملاء، موردون، موظفون.

## 6. النشر (كل خطوة بموافقة المالك)

1. دمج PR في `main` بعد الموافقة.
2. **قاعدة البيانات**: `supabase db push` إلى الإنتاج يدوياً، بعد عرض قائمة migrations المعلّقة على المالك وموافقته. (لا ربط تلقائي GitHub ⇄ Supabase في البداية — PRD/القرار السابق.)
3. **الواجهة**: Vercel ينشر `main` بعد تطبيق migrations (الترتيب: قاعدة البيانات أولاً، لأن التغييرات متوافقة للخلف).
4. فحص ما بعد النشر: مستشارو Supabase، صفحة الصحة، اختبار دخان (دخول، فاتورة تجريبية في شركة اختبار على الإنتاج).
5. **التراجع**: الواجهة عبر Vercel rollback؛ قاعدة البيانات بـ migration تصحيحية جديدة (لا حذف migrations). نسخ احتياطي يومي من Supabase + **[قرار تقني]** تفعيل Point-in-Time Recovery قبل أول عميل حقيقي.

## 7. معايير «تم» لكل مهمة
- الاختبارات (pgTAP، Vitest، Playwright) ناجحة محلياً وفي CI.
- RLS والأذونات مغطاة باختبارات للجداول/الدوال الجديدة.
- لقطات الواجهة مرفقة ومراجعة بالعربية RTL على موبايل وكمبيوتر.
- لا تغيير على توقيع RPC قائم.
- `graphify update .` بعد تعديل الكود (حسب CLAUDE.md المشروع).
- المالك وافق على PR.
