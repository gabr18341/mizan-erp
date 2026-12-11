# TRD 00 — المعمارية العامة

> الحالة: مسودة للمراجعة · التاريخ: 2026-11-25 · المرجع: PRD 00–08
> **[قرار تقني]** = قرار اتخذه فريق التخطيط ويُراجع قبل التنفيذ.

## 1. الصورة الكاملة

```
┌──────── المتصفح / PWA ─────────────────────────┐
│ 1 · Presentation: واجهة التاجر · واجهة المحاسب  │
│     نقطة البيع (Service Worker + IndexedDB)     │
└───────────────┬────────────────────────────────┘
                │ HTTPS (cookies الجلسة)
┌───────────────▼──── Vercel (dub1) ─────────────┐
│ 2 · Actions: Server Actions · Route Handlers    │
│ 3 · Service: خدمات الوحدات (TypeScript)         │
│ 4 · Repository: supabase-js بجلسة المستخدم      │
└───────────────┬────────────────────────────────┘
                │ HTTPS + JWT المستخدم
┌───────────────▼────────────────────────────────┐
│ Supabase (eu-west-1)                            │
│  Auth · Data API (PostgREST) · Storage          │
│  PostgreSQL 17: public (جداول RLS + RPC)        │
│                 private (دوال داخلية) · audit   │
└────────────────────────────────────────────────┘
```

- **التطبيق مقسّم إلى أربع طبقات**: Presentation ← Actions ← Service ← Repository، فوق قاعدة البيانات (التفاصيل والقواعد في **TRD 08**). المتصفح لا يتصل بـ Supabase مباشرة؛ كل الطلبات تمر بـ Actions على Vercel، باستثناء نقطة البيع بدون اتصال التي تعمل على مستودعها المحلي.
- **قواعد العمل في قاعدة البيانات وحدها**: طبقة Service تنسّق ولا تُكرر قواعد الترحيل أو الصلاحيات؛ كل كتابة تنتهي بـ RPC في Postgres.
- Server Components في Next.js تستخدم عميل Supabase بجلسة المستخدم نفسه (cookies عبر `@supabase/ssr`)، فتطبَّق RLS دائماً. **لا service role في أي مكان.**

## 2. التقنيات والإصدارات [قرار تقني]

| الطبقة | الاختيار |
|---|---|
| اللغة | TypeScript (strict) |
| الواجهة | Next.js (أحدث إصدار مستقر عند البدء)، React، App Router |
| التنسيق | Tailwind CSS + shadcn/ui (Radix) مع RTL |
| النماذج | react-hook-form + zod (نفس مخطط zod للتحقق في الواجهة) |
| جلب البيانات | TanStack Query في مكونات العميل؛ Server Components للقراءة الأولية |
| قاعدة البيانات | Supabase Postgres 17، migrations بـ Supabase CLI |
| أنواع TypeScript | مولّدة من المخطط (`supabase gen types`) |
| التخزين المحلي (POS) | IndexedDB عبر Dexie |
| Service Worker | Serwist (خليفة next-pwa) |
| الترجمة | next-intl |
| اختبارات قاعدة البيانات | pgTAP عبر `supabase test db` |
| اختبارات الوحدة | Vitest |
| اختبارات الواجهة | Playwright |
| Excel | SheetJS (قراءة في المتصفح، ثم إرسال صفوف JSON لـ RPC) |
| مدير الحزم | pnpm |

## 3. هيكل المستودع [قرار تقني]

مستودع واحد وتطبيق Next.js واحد (لا monorepo في البداية). تنظيم `src/` حسب الطبقات الأربع مفصّل في **TRD 08 §3**؛ الهيكل العام:

```
mizan-erp/
├─ docs/
│  ├─ prd/  ├─ trd/  └─ plans/
├─ supabase/
│  ├─ config.toml
│  ├─ migrations/          # ملف لكل تغيير: YYYYMMDDHHMMSS_<module>_<desc>.sql
│  ├─ seed.sql             # بيانات تطوير وهمية فقط
│  └─ tests/               # pgTAP: <module>/<feature>.test.sql
├─ src/
│  ├─ app/
│  │  ├─ (auth)/           # الدخول، التسجيل، الدعوات
│  │  ├─ (app)/[companyId]/ # التطبيق: dashboard, sales, inventory, ...
│  │  ├─ pos/[terminalId]/ # نقطة البيع (شاشة كاملة، offline)
│  │  ├─ share/[token]/    # الروابط العامة للمستندات (واتساب)
│  │  └─ admin/            # لوحة إدارة المنصة
│  ├─ components/ui/       # مكونات التصميم
│  ├─ features/<module>/   # مكونات وhooks وmutations كل وحدة
│  ├─ lib/supabase/        # عملاء المتصفح والخادم
│  ├─ pos/                 # جهاز نقطة البيع: التخزين المحلي (Dexie)، الطابور، المزامنة، التسليم بين الكاشيرين، الرمز، الطباعة (TRD 04)
│  ├─ lib/pos/             # باركود الميزان، مشاكل المزامنة، جلسة الشاشة
│  ├─ lib/nav/             # روابط الإصلاح ومسار العودة (TRD 05 §2)
│  ├─ lib/money/           # حساب المبالغ والتقريب والعملات
│  ├─ i18n/                # ar.json, en.json
│  └─ types/database.ts    # مولّد
├─ e2e/                    # Playwright
└─ .github/workflows/
```

## 4. البيئات [قرار تقني]

| البيئة | قاعدة البيانات | الواجهة | الاستخدام |
|---|---|---|---|
| محلية | Supabase CLI (Docker) | `pnpm dev` | التطوير وتشغيل الاختبارات |
| معاينة | Supabase Branch لكل Pull Request (أو مشروع staging منفصل) | Vercel Preview | مراجعة الواجهة والاختبارات |
| إنتاج | `uejknzetftaujpseeqew` | Vercel Production | العملاء |

- التطبيق على الإنتاج (migrations، النشر) **فقط بموافقة المالك على كل خطوة**.
- أسرار البيئة في Vercel وملف `.env.local` محلياً (غير مرفوع). الواجهة تحتاج فقط `NEXT_PUBLIC_SUPABASE_URL` و`NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`.

## 5. نموذج الأمان (ملخص؛ التفاصيل في TRD 01)

1. **المصادقة**: Supabase Auth (بريد + كلمة مرور). JWT لكل طلب.
2. **العزل**: كل جدول أعمال فيه `company_id`؛ RLS يسمح فقط للأعضاء النشطين.
3. **التفويض**: كل RPC تبدأ بـ `private.authorize(company_id, permission, branch_id)` التي تتحقق من: العضوية، الإذن، نطاق الفرع، حالة الاشتراك (للكتابة). فشلها يرمي خطأ برمز معروف.
4. **الكتابة**: جداول المستندات والقيود والحركات **لا تقبل INSERT/UPDATE/DELETE من دور `authenticated`** (لا سياسات كتابة + سحب الصلاحيات)؛ الكتابة فقط عبر RPC بـ `security definer`.
5. **البيانات الرئيسية البسيطة** (التصنيفات مثلاً) أيضاً عبر RPC للحفاظ على التدقيق الموحد. **[قرار تقني]**
6. **التدقيق**: triggers على كل جدول تكتب في `audit.log` مع `auth.uid()` وسياق الطلب.
7. **الروابط العامة**: دالة واحدة مكشوفة لدور `anon` تقبل رمزاً عشوائياً وتعيد مستنداً واحداً للعرض.
8. **تحديد معدل الطلبات** في ثلاث طبقات: Supabase Auth، ودالة `db_pre_request` في قاعدة البيانات، وVercel Firewall (TRD 07 §1).

## 6. تدفق عملية نموذجية (ترحيل فاتورة مبيعات)

المسار عبر الطبقات: النموذج ← Server Action `postSalesInvoice` ← `salesService` ← `salesRepo` ← RPC (TRD 08 §4).

1. المستخدم يحفظ المسودة ← `sales_invoice_save_draft(payload)` يتحقق ويحفظ السطور.
2. يضغط «ترحيل» ← `sales_invoice_post(invoice_id)` في معاملة واحدة:
   - `authorize(..., 'sales.invoice.post', branch)`
   - قفل المستند (`for update`) والتحقق من الحالة `draft`
   - التحقق من الفترة المفتوحة، الائتمان، الكميات
   - تخصيص الرقم من سلسلة الفرع
   - إنشاء حركات المخزون (FEFO للتشغيلات) وتحديث الأرصدة والتكلفة
   - إنشاء القيد (مبيعات، ضريبة، تحصيل، تكلفة) والتحقق من التوازن
   - تحديث الحالة `posted` + سطر تدقيق
3. الواجهة تُبطل ذاكرة TanStack Query للفاتورة والتقارير.

## 7. الأداء [قرار تقني]
- فهارس على كل `company_id` وكل مفتاح أجنبي وكل عمود في سياسات RLS.
- استدعاءات `auth.uid()` داخل السياسات ملفوفة بـ `(select ...)`.
- أرصدة المخزون في جدول مُحدّث داخل المعاملة (لا حساب من الحركات عند كل قراءة).
- التقارير الثقيلة عبر دوال SQL تُرجع مجاميع، لا جلب صفوف للواجهة.
- ترقيم الصفحات بالمؤشر (keyset) في القوائم الطويلة.
- تقسيم (partitioning) جداول `journal_lines` و`stock_moves` يُؤجَّل حتى تتجاوز عشرات الملايين من الصفوف.

## 8. المراقبة [قرار تقني]
- سجلات Supabase وVercel، وتفعيل `pg_stat_statements`.
- جدول `sync_issues` لفواتير نقطة البيع التي فشلت مزامنتها (يظهر للمالك والمحاسب).
- فحص دوري لمستشار Supabase (security/performance advisors) قبل كل نشر.

## 9. خريطة وثائق TRD

| الوثيقة | المحتوى |
|---|---|
| TRD 01 | أساس قاعدة البيانات: الاصطلاحات، العزل، الصلاحيات، RLS، التدقيق، الترقيم، المال |
| TRD 02 | مخطط الجداول لكل وحدة |
| TRD 03 | فهرس RPC وتواقيعها وأخطاؤها |
| TRD 04 | نقطة البيع بدون اتصال وبروتوكول المزامنة |
| TRD 05 | الواجهة الأمامية |
| TRD 06 | الاختبار، CI، والنشر |
| TRD 07 | الالتزامات التقنية الإلزامية: تحديد معدل الطلبات، RLS، الفهارس |
| TRD 08 | المعمارية الطبقية: Presentation · Actions · Service · Repository |
