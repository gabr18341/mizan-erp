# TRD 08 — المعمارية الطبقية: Presentation · Actions · Service · Repository

> قرار المالك: تقسيم التطبيق إلى أربع طبقات. هذه الوثيقة تحدد مسؤولية كل طبقة وقواعدها، وتُعدّل TRD 05 §2 وTRD 07 §1.6 (انظر §7).
> **[قرار تقني]** = تفصيل للمراجعة. الرسم: Whiteboard «معمارية ميزان».

## 1. الصورة

```
1 · Presentation   React Server/Client Components، صفحات وواجهات، POS UI
        │  تستدعي فقط ↓
2 · Actions        Server Actions (كتابة) · Route Handlers GET (قراءات العميل) · syncPosBatch
        │
3 · Service        خدمات الوحدات بلغة TypeScript (تنسيق، تحويل أخطاء، تجهيز عرض)
        │
4 · Repository     الوصول للبيانات: supabase-js بجلسة المستخدم · Dexie المحلي لنقطة البيع
        │  HTTPS + JWT المستخدم
   قاعدة البيانات  RPC آمنة + RLS + تدقيق  ← المصدر الوحيد لقواعد العمل
```

**قاعدة الاتجاه**: كل طبقة تستدعي التي تحتها مباشرة فقط. لا قفز (Presentation لا تستدعي Service ولا Repository)، ولا استدعاء للأعلى. يُفرض بقاعدة ESLint (`eslint-plugin-boundaries`) تُفشل CI **[قرار تقني]**.

**استثناء واحد مسموح**: Server Components في طبقة العرض تستدعي **Service** مباشرة للقراءة الأولية للصفحة (بدون Action)، لأن Server Component يعمل على الخادم أصلاً وإضافة Action للقراءة لا تضيف شيئاً. الكتابة دائماً عبر Actions.

## 2. مسؤوليات كل طبقة

### 1 · Presentation (العرض)
- **يفعل**: عرض البيانات، النماذج، التنقل، حالة الواجهة، الترجمة، الطباعة، روابط واتساب، تحقق zod الفوري لتجربة المستخدم.
- **لا يفعل**: لا يستورد `supabase-js`، لا يعرف أسماء الجداول أو RPC، لا يحسب أرصدة أو قيوداً.
- **المكونات**: Server Components للصفحات، Client Components للتفاعل، TanStack Query في العميل يستدعي Route Handlers للقراءة وServer Actions للكتابة.

### 2 · Actions (نقاط الدخول)
- **Server Actions** لكل عملية كتابة: `postSalesInvoice`, `saveItem`, `setExchangeRate`...
  1. التحقق من المدخلات بمخطط zod (نفس المخطط المستخدم في النموذج).
  2. الحصول على جلسة المستخدم (`@supabase/ssr` من cookies)؛ لا جلسة ⇒ خطأ `NOT_AUTHENTICATED`.
  3. استدعاء دالة Service واحدة.
  4. إرجاع نتيجة موحدة `{ ok: true, data, warnings } | { ok: false, code, detail }` و`revalidatePath/revalidateTag` عند الحاجة.
- **Route Handlers (GET)** للقراءات التفاعلية من العميل (البحث، القوائم بالتمرير، التقارير المفلترة): قابلة للتخزين المؤقت وتعمل بالتوازي، بعكس Server Actions.
- **`syncPosBatch`**: نقطة دخول مزامنة نقطة البيع (TRD 04).
- **لا يفعل**: لا منطق عمل، لا استدعاء Repository مباشرة.
- كل الملفات `'use server'` أو `route.ts` فقط في هذه الطبقة.

### 3 · Service (الخدمات)
- خدمة لكل وحدة: `salesService`, `purchasesService`, `inventoryService`, `accountingService`, `posService`, `hrService`, `reportService`, `platformService`.
- **يفعل**: تنسيق أكثر من استدعاء Repository (مثل: حفظ مسودة ثم ترحيلها، أو جمع بيانات صفحة من عدة مصادر)، تحويل رموز أخطاء قاعدة البيانات إلى أخطاء نطاق مكتوبة الأنواع، تجهيز البيانات للعرض (التنسيق، التجميع البسيط، أسماء الحقول للواجهة)، إنشاء روابط المشاركة ونص رسائل واتساب.
- **قاعدة إلزامية**: **لا قواعد محاسبية أو مخزنية أو صلاحيات هنا**. الترحيل، التوازن، الأرصدة، FEFO، التكلفة، الفترات، الائتمان، الصلاحيات: كلها في RPC داخل قاعدة البيانات (D17، الطريقة أ). الخدمة لا تُكرر هذه القواعد ولا تتخذ قراراً يعتمد عليها؛ تحقق الواجهة لراحة المستخدم فقط.
- كود TypeScript نقي قابل للاختبار بـ Vitest، يستقبل Repository كمعامل (حقن تبعيات بسيط) لتسهيل الاختبار.

### 4 · Repository (الوصول للبيانات)
- **مستودعات الخادم**: الطبقة **الوحيدة** التي تستورد `supabase-js`. دالة لكل RPC (`salesRepo.postInvoice(companyId, invoiceId, approval)` ⇒ `supabase.rpc('sales_invoice_post', …)`) ولكل قراءة (جداول/views تحت RLS أو RPC تقارير).
  - تعمل دائماً بعميل الخادم المبني على جلسة المستخدم ⇒ RLS والتفويض داخل RPC يُطبَّقان. **لا service role** (الالتزام قائم).
  - تُرجع أنواعاً مولّدة من المخطط (`types/database.ts`)، وتحوّل أخطاء PostgREST إلى `{code, detail}` موحدة (TRD 03 §1).
- **المستودع المحلي لنقطة البيع**: Dexie/IndexedDB على الجهاز (الكتالوج، الطابور، الورديات، الفواتير المعلّقة). يستدعيه `posService` الخاص بالعميل (انظر §4).

## 3. هيكل المجلدات [قرار تقني]

```
src/
├─ app/                         # 1 · Presentation (الصفحات والتخطيطات)
│  ├─ (app)/[companyId]/...     #   Server Components
│  ├─ pos/[terminalId]/...      #   واجهة نقطة البيع (Client)
│  ├─ share/[token]/...
│  └─ api/<module>/.../route.ts # 2 · Actions: Route Handlers (GET)
├─ components/                  # 1 · Presentation: مكونات مشتركة وui
├─ features/<module>/
│  ├─ components/               # 1 · Presentation
│  ├─ actions.ts                # 2 · Actions ('use server')
│  ├─ service.ts                # 3 · Service
│  ├─ repository.ts             # 4 · Repository (خادم)
│  └─ schemas.ts                # zod مشتركة بين 1 و2
├─ pos/                         # نقطة البيع على الجهاز
│  ├─ client-service.ts         # 3 · Service (عميل): السلة، الحساب، الطابور
│  └─ local-repository.ts       # 4 · Repository (محلي): Dexie
├─ lib/supabase/server.ts       # 4 · عميل الخادم بجلسة المستخدم
├─ lib/money/                   # مشترك (حسابات عرض فقط)
└─ types/database.ts            # مولّد
```

قواعد الاستيراد (ESLint boundaries):
| الطبقة | يُسمح لها باستيراد |
|---|---|
| Presentation | Actions، schemas، lib/money، components؛ و**Service** من Server Components فقط |
| Actions | Service، schemas |
| Service | Repository، schemas، lib/money |
| Repository | lib/supabase، types؛ (المحلي: Dexie) |

## 4. المسارات الأساسية

**كتابة (ترحيل فاتورة)**
`InvoiceForm` → `postSalesInvoice` (Action: zod + جلسة) → `salesService.post()` → `salesRepo.postInvoice()` → RPC `sales_invoice_post` (authorize + ترحيل ذري + تدقيق) → النتيجة تعود بنفس المسار → `revalidateTag('sales')`.

**قراءة صفحة**
Server Component `InvoicesPage` → `salesService.listInvoices()` → `salesRepo.list()` (select تحت RLS) → عرض.

**قراءة تفاعلية**
`ItemSearch` (Client) → `GET /api/inventory/items?q=` (Route Handler) → `inventoryService.search()` → `inventoryRepo.lookup()` → RPC `item_lookup`.

**نقطة البيع**
- بدون اتصال: `PosScreen` → `posClientService` (حساب السلة، الترقيم المحلي) → `localRepository` (Dexie). لا شبكة.
- عند الاتصال: طابور `posClientService` → Action `syncPosBatch` → `posService.sync()` → `posRepo.sync()` → RPC `pos_sync` (idempotent). النتائج تُكتب في `localRepository`.
- التحديث: `pos_bootstrap`/`pos_delta` بنفس المسار (Route Handler GET).

**الرابط العام**
`/share/[token]` (Server Component) → `platformService.publicDocument(token)` → `shareRepo.view(token)` بعميل `anon` (بلا جلسة) → RPC `public_document_view`.

## 5. الأداء والشبكة [قرار تقني]
- الطلبات تمر عبر Vercel، فتُضبط منطقة دوال Vercel على **`dub1` (دبلن)** بجوار Supabase في أيرلندا (eu-west-1)، حتى لا تضيف القفزة الإضافية زمناً يُذكر.
- القراءة الأولية في Server Components تقلل عدد الطلبات من موبايل على إنترنت ضعيف (صفحة واحدة بدل عدة طلبات).
- Route Handlers للقراءة تستخدم `Cache-Control` الخاص بالمستخدم (`private`) حيث يناسب.

## 6. الاختبار لكل طبقة
| الطبقة | الاختبار |
|---|---|
| Presentation | Playwright (المسارات)، لقطات RTL |
| Actions | Vitest: رفض المدخلات غير الصالحة، رفض غياب الجلسة، شكل النتيجة الموحد |
| Service | Vitest بمستودع وهمي: التنسيق وتحويل الأخطاء |
| Repository | اختبارات تكامل على Supabase المحلي؛ وقواعد العمل نفسها مغطاة بـ pgTAP (TRD 06) |
| حدود الطبقات | ESLint boundaries في CI |

## 7. ما تغيّر في الوثائق السابقة
| الوثيقة | قبل | بعد |
|---|---|---|
| TRD 05 §2 | الكتابة من العميل مباشرة عبر `supabase.rpc`؛ لا Server Actions | الكتابة عبر Server Actions ← Service ← Repository؛ العميل لا يتصل بـ Supabase مباشرة |
| TRD 07 §1.6 | `/share` تستدعي RPC من المتصفح ليُرى IP الزائر | `/share` تمر عبر الخادم؛ الحد لكل IP يطبّقه **Vercel Firewall**، وقاعدة البيانات تطبّق الحد لكل رمز ولكل مستخدم |
| TRD 00 §3 | هيكل مجلدات عام | هيكل §3 أعلاه |
| ثابت | D17: القواعد في RPC داخل قاعدة البيانات · RLS · التدقيق · لا service role · تواقيع RPC ثابتة · حدود الطلبات في قاعدة البيانات لكل مستخدم | — |
