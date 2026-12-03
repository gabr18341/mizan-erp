# TRD 05 — الواجهة الأمامية

> المرجع: PRD 08. **[قرار تقني]** = للمراجعة.

## 1. المسارات

| المسار | النوع | الوصف |
|---|---|---|
| `/login`, `/signup`, `/invite/[token]` | عام | المصادقة |
| `/onboarding` | مستخدم بلا شركة | معالج إنشاء الشركة |
| `/[companyId]` | لوحة | لوحة المالك/المحاسب حسب الدور |
| `/[companyId]/sales/...` | | الفواتير، المرتجعات، العملاء، التحصيل، الديون |
| `/[companyId]/purchases/...` | | |
| `/[companyId]/inventory/...` | | الأصناف، الأرصدة، التحويل، الجرد، الإتلاف، الملصقات |
| `/[companyId]/accounting/...` | واجهة المحاسب | الحسابات، القيود، السندات، الفترات |
| `/[companyId]/hr/...` | | الموظفون، الحضور، السلف، الرواتب |
| `/[companyId]/reports/...` | | |
| `/[companyId]/settings/...` | | الشركة، الفروع، المستخدمون، الأجهزة، الضرائب، الاستيراد |
| `/pos/[terminalId]` | عميل كامل، offline | نقطة البيع |
| `/share/[token]` | عام (anon) | عرض المستند وطباعته |
| `/admin` | مدير المنصة | الاشتراكات |

- `middleware` (proxy) يجدّد جلسة Supabase ويعيد التوجيه لغير المسجلين؛ **لا يُعتمد عليه للتفويض** (التفويض في قاعدة البيانات).
- الشركة النشطة في المسار (`[companyId]`) لا في حالة عامة، فيمكن فتح شركتين في تبويبين (المحاسب الخارجي).

## 2. الوصول للبيانات

> **مُحدَّث**: الوصول للبيانات يتبع الطبقات الأربع في **TRD 08**. الواجهة لا تستورد `supabase-js`.

- **القراءة الأولية**: Server Components تستدعي Service (← Repository) مباشرة.
- **القراءة التفاعلية**: TanStack Query في العميل يستدعي Route Handlers (`GET /api/<module>/...`).
- **الكتابة**: Server Actions فقط، عبر hook موحد:
  ```ts
  const post = useActionMutation(postSalesInvoice, { invalidate: [['sales_invoices'], ['dashboard']] });
  ```
- `useActionMutation` يتعامل مع النتيجة الموحدة `{ok, data, warnings} | {ok:false, code, detail}`، ويترجم الرموز (TRD 03 §1) إلى رسائل بشرية، ويعرض `warnings`، ويفتح حوار PIN تلقائياً عند `APPROVAL_REQUIRED`، ويعرض رسالة الانتظار عند `RATE_LIMITED`.
- الأنواع مولدة من المخطط؛ مخططات zod في `features/<module>/schemas.ts` مشتركة بين النموذج والـ Action.

## 3. واجهتا التاجر والمحاسب
- `useAudience()` يحدد الواجهة من الدور (owner/cashier/storekeeper ⇒ تاجر؛ accountant ⇒ محاسب)، مع مفتاح تبديل للمالك.
- مفاتيح الترجمة مزدوجة حيث يلزم: `sales.invoice.post.merchant = "اعتمد البيع"`, `sales.invoice.post.accountant = "ترحيل الفاتورة"`.
- الوحدات المخفية (`companies.settings.hidden_modules`) تُزال من التنقل والبحث والإجراءات السريعة.

## 4. نظام التصميم
- `tailwind` theme من رموز PRD 08 §2 (CSS variables، جاهزة للوضع الداكن لاحقاً).
- خطوط Alexandria وIBM Plex Sans Arabic بـ `next/font/local` (ملفات woff2 في المستودع، subset عربي + لاتيني).
- `dir="rtl"` على `<html>`؛ استخدام الخصائص المنطقية (`ms-`, `me-`, `ps-`) فقط؛ فحص lint يمنع `ml-/mr-/pl-/pr-` **[قرار تقني]**.
- الأرقام `font-variant-numeric: tabular-nums` في الجداول والمبالغ.
- **قاعدة دائمة (قرار المالك 2026-12-03): كل جزء من الواجهة مكوّن قابل لإعادة الاستخدام.** تُركَّب الشاشات من المكونات المشتركة في `src/components/ui/` فقط (أزرار، حقول، جداول بطاقات على الجوال، قوائم، تنبيهات وأخطاء، نوافذ تأكيد ونماذج، رأس صفحة، ترقيم صفحات، شجرة…). ممنوع في ملفات `src/features/**` و`src/app/**` استخدام `<button>/<input>/<select>/<textarea>/<table>/<dialog>` والنماذج الخام ولا `className` ولا `style`؛ التنويعات تأتي من props المكوّن. تُنفَّذ القاعدة بـ ESLint (`no-restricted-syntax` في `eslint.config.mjs`) وتفشل CI عند المخالفة. الملفات القديمة (المحاسبة والمنصة وشاشات كتالوج المخزون كما هي) في قائمة استثناء `eslint-legacy-ui-files.json` التي **لا يجوز أن تكبر أبداً** (يثبّتها `src/components/ui/__tests__/ui-rule.test.ts`)؛ تُرحَّل في خطوة أخيرة مخصصة ثم تُحذف القائمة. دليل المكونات: `src/components/ui/README.md`، ومعرضها في `/design/components`.
- مكون `<Money value currency />` و`<MoneyInput />` يعتمدان على `src/lib/money` (decimal.js) في شاشات المحاسبة؛ شاشات المخزون وحزم المتصفح تعرض الأرقام نصوصاً فقط (`fmtNum`) ولا تستورد decimal.js **[قرار تقني]**.

## 5. الأداء على الإنترنت الضعيف
- ميزانية: JavaScript أولي لصفحات التاجر أقل من 200KB مضغوطة **[قرار تقني]**؛ فحص في CI (bundle analyzer).
- الصور بـ `next/image`؛ صور الأصناف مصغرة.
- Skeletons بدل الشاشات الفارغة؛ إعادة المحاولة التلقائية في TanStack Query.
- PWA للتطبيق كله (تثبيت على الشاشة الرئيسية)؛ لكن العمل بدون اتصال للـ POS فقط. باقي الصفحات تعرض شريط «بدون اتصال» وتمنع الحفظ.

## 6. الطباعة والمستندات
- مكون `<PrintableDocument type size lang>` يستخدمه: الفاتورة A4، الإيصال 80/58، كشف الحساب، قسيمة الراتب، ملصقات الباركود.
- اللغة: `ar` / `en` / `both` (عمودان).
- صفحة `/share/[token]` تستخدم نفس المكون، مع زر تنزيل PDF عبر طباعة المتصفح **[قرار تقني]** (لا توليد PDF على الخادم في البداية).
- الباركود: `JsBarcode` (EAN-13/Code128)؛ QR: `qrcode`.

## 7. واتساب
```ts
whatsappLink(phone: string, text: string) =>
  `https://wa.me/${normalizeSudanPhone(phone)}?text=${encodeURIComponent(text)}`
```
- `normalizeSudanPhone`: يحوّل `09xxxxxxxx` إلى `2499xxxxxxxx` ويزيل المسافات والرموز.
- القوالب في إعدادات الشركة بمتغيرات `{customer_name} {number} {total} {link}`.

## 8. الاستيراد من Excel
- قراءة الملف في المتصفح (SheetJS) ⇒ تحويل الأعمدة حسب القالب ⇒ `import_<kind>_validate` ⇒ جدول معاينة بالأخطاء لكل صف ⇒ `import_<kind>_apply`.
- قوالب Excel قابلة للتنزيل مولّدة من نفس تعريف الأعمدة.

## 9. إمكانية الوصول والجودة
- ESLint + `jsx-a11y`، Prettier، TypeScript strict.
- أهداف اللمس ≥ 44px؛ تباين AA للرموز (فحص آلي في Storybook أو اختبار وحدة للألوان) **[قرار تقني]**.
- كل نموذج يعمل بلوحة المفاتيح؛ شاشة POS باختصارات موثقة (F1 بحث، F2 عميل، F4 خصم، F8 تعليق، F12 دفع) **[قرار تقني]**.
