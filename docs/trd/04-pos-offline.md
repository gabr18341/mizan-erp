# TRD 04 — نقطة البيع بدون اتصال وبروتوكول المزامنة

> المرجع: PRD 04 §5. **[قرار تقني]** = للمراجعة.

## 1. المكونات

```
/pos/[terminalId]  (صفحة عميل بالكامل، 'use client')
  ├─ Service Worker (Serwist): يخزّن هيكل التطبيق والخطوط والأيقونات (precache)
  ├─ Dexie (IndexedDB): قاعدة "mizan-pos-<companyId>"
  ├─ catalog-sync: يحدّث البيانات المرجعية (bootstrap / delta)
  ├─ outbox: طابور المستندات غير المرفوعة
  └─ sync-worker: يرفع الطابور ويعالج النتائج
```

- مسار `/pos` يجب أن يعمل بعد إعادة تحميل الصفحة بدون شبكة ⇒ الصفحة ومكوناتها في precache، وكل بياناتها من IndexedDB (لا Server Components في مسار POS).
- الجلسة: رمز Supabase المحفوظ يُجدّد عند الاتصال. بدون اتصال تُعتمد هوية الكاشير على **PIN محلي** فقط.

## 2. مخطط IndexedDB [قرار تقني]

| المخزن | المفتاح | المحتوى |
|---|---|---|
| `meta` | key | `terminal`, `company`, `branch`, `lastBootstrapAt`, `lastDeltaAt`, `numberCounter`, `subscriptionEndsAt`, `schemaVersion` |
| `items` | id | الصنف + وحداته + ضريبته |
| `barcodes` | barcode | `{item_id, item_unit_id}` |
| `prices` | item_unit_id | السعر بعملة الصنف (بعد تطبيق سعر الفرع) |
| `rates` | currency | `{rate, effective_at}` |
| `stock` | `[item_id+batch_id]` | الكمية التقريبية + `expiry_date` (للتنبيه وFEFO) |
| `customers` | id | العملاء المسموح لهم بالفرع + `balance`, `credit_limit`, `snapshot_at` |
| `users` | member_id | الاسم، الدور، الأذونات، `pin_hash` (bcrypt)، حد الخصم |
| `quickButtons` | position | |
| `settings` | key | الضريبة، التقريب، صيغة باركود الميزان، الطباعة، قوالب واتساب |
| `outbox` | client_uuid | المستند كاملاً + `status` (`pending`,`sending`,`synced`,`rejected`) + `attempts` + `lastError` |
| `shifts` | client_uuid | الوردية الحالية والسابقة غير المرفوعة |
| `held` | id | الفواتير المعلّقة (محلية فقط، لا تُرفع) |

- كل المبالغ تُخزّن كنصوص عشرية وتُحسب بمكتبة عشرية (`decimal.js`) لا بـ `number` **[قرار تقني]**.

## 3. التهيئة والتحديث

1. **تسجيل الجهاز** (متصل، أول مرة): `terminal_register` ⇒ حالة `pending` ⇒ المالك/مدير الفرع يعتمد ⇒ الجهاز يستلم `terminal_id` و`code`.
2. **Bootstrap**: `pos_bootstrap(terminal_id)` يعيد كل البيانات المرجعية للفرع (مضغوطة gzip عبر HTTP). الحجم المتوقع لـ 10,000 صنف: أقل من 3MB **[تقدير]**.
3. **Delta وسعر الصرف** (قرار المالك — بلا أي استطلاع دوري): طلب واحد `pos_delta(terminal_id, since)` عبر Route Handler (`GET /api/pos/delta`) يعيد الصفوف المتغيرة منذ `since` (بالاعتماد على `updated_at` + جداول الحذف المنطقي) **ومعها سعر الصرف الحالي**، فلا يوجد طلب منفصل للسعر. يُستدعى عند أحداث محددة فقط:
   - عند فتح الوردية؛
   - عند عودة الشبكة بعد انقطاع (حدث `online`)؛
   - عند عودة الكاشير إلى الشاشة بعد ابتعاده عنها (حدث `visibilitychange` إلى `visible`).
   مع حد أدنى 60 ثانية بين طلبين متتاليين حتى لا تتكرر الطلبات عند تبديل الشاشة بسرعة **[قرار تقني]**. لا يُستخدم Realtime ولا اتصال مباشر من المتصفح بـ Supabase (TRD 08). كل طلبات الجهاز (bootstrap، delta، المزامنة) تمر بطبقة Actions.
   **الأثر المقبول**: إذا غيّر المالك السعر أو صنفاً والكاشير يعمل دون انقطاع، يصل التغيير عند أول حدث من الثلاثة؛ وكل فاتورة تحفظ السعر الذي صدرت به، والخادم يقبل سعر الفاتورة كما هو (§4)، فلا أثر محاسبي. تنبيه «السعر أقدم من 24 ساعة» يبقى كما هو.
4. إذا مرّ أكثر من 7 أيام على آخر bootstrap يُعاد كاملاً.

## 4. إنشاء فاتورة على الجهاز

```ts
type PosInvoice = {
  client_uuid: string;          // UUIDv7
  number: string;               // `${terminal.code}-${String(counter).padStart(6,'0')}`
  shift_client_uuid: string;
  cashier_member_id: string;
  approver_member_id?: string;  // إن احتاجت موافقة PIN
  client_created_at: string;    // ISO مع المنطقة
  customer_id: string | null;   // null = العميل النقدي
  customer_snapshot?: { name: string; phone: string };  // عميل نقدي باسم وهاتف
  currency: 'SDG';
  rate_used: { USD: string; effective_at: string };
  lines: Array<{ item_id; item_unit_id; qty; unit_price; discount; tax_id; tax_amount;
                 line_total; weight_from_barcode: boolean; suggested_batches?: [...] }>;
  totals: { subtotal; discount_total; tax_total; total };
  payments: Array<{ method: 'cash'|'bank'|'credit'|'cash_usd'; amount; currency; reference?; }>;
  change_due: string;
  type: 'invoice' | 'return';
  original_client_uuid?: string; original_invoice_id?: string;
};
```

- العدّاد يزداد ويُحفظ **في نفس معاملة IndexedDB** التي تحفظ الفاتورة في `outbox`.
- الطباعة تحدث بعد نجاح الحفظ المحلي فقط.
- **سياسة الأسعار**: الخادم يقبل `unit_price` و`line_total` كما هي (ما دفعه الزبون) ولا يعيد حسابها؛ يسجّل فرق السعر عن السعر الحالي في `warnings` فقط. خصم يتجاوز حد الكاشير دون `approver_member_id` صالح ⇒ تُقبل الفاتورة لكن تُفتح `sync_issue` للمراجعة **[قرار تقني]** — لأن البيع حدث فعلاً والنقود استُلمت.

## 5. بروتوكول المزامنة

**الطلب**: `pos_sync(terminal_id, batch)` حيث `batch = { shifts: [...], cash_movements: [...], invoices: [...], shift_closes: [...] }`، بحد أقصى 50 مستنداً لكل طلب، مرتبة زمنياً **[قرار تقني]**.

**المعالجة على الخادم** (لكل مستند في معاملة فرعية — `begin ... exception ... end` في plpgsql):
1. `client_uuid` موجود مسبقاً ⇒ أعد `{status:'duplicate', id, number}` (idempotent).
2. تحقق: الجهاز نشط وتابع للشركة والفرع، العضو (`cashier_member_id`) عضو نشط بإذن `pos.use` في هذا الفرع وقت إنشاء المستند.
3. حدّد تاريخ الترحيل: `client_created_at::date` إن كانت الفترة مفتوحة، وإلا `first_open_date` مع تحذير `POSTED_IN_LATER_PERIOD`.
4. أنشئ الفاتورة (`origin='pos'`) ⇒ `allocate_fefo` من الأرصدة الفعلية (يتجاهل `suggested_batches` عند الاختلاف) ⇒ `apply_stock_move` (يسمح بالسالب ⇒ `NEGATIVE_STOCK` ما دام إعداد الشركة `allow_negative_stock` مفعّلاً؛ إن كان موقوفاً (قرار المالك O10) يرفض المحرك السطر بـ`INSUFFICIENT_STOCK` فتُرفض الفاتورة كلها ⇒ الخطوة 5 بـ`rejected`) ⇒ قيد الإيراد، وقيد التكلفة منفصلاً (R20) ⇒ التدقيق.
5. نجاح ⇒ `{status:'posted', id, number}`. فشل ⇒ أدخل في `sync_issues` وأعد `{status:'rejected', issue_id, error_code}`.

**الرد**: `{ results: [{client_uuid, status, id?, issue_id?, warnings?}], server_time }`.

**الجهاز**:
- `posted`/`duplicate` ⇒ `outbox.status='synced'`؛ تُحذف المستندات المتزامنة بعد 30 يوماً **[قرار تقني]**.
- `rejected` ⇒ `status='rejected'` وتبقى ظاهرة في الجهاز؛ تُحل من لوحة `sync_issues` على الخادم (تصحيح الصنف/العميل ثم إعادة الترحيل من الحمولة المحفوظة في الخادم)، ثم تحدّث `pos_delta` حالتها على الجهاز.
- خطأ شبكة/مهلة ⇒ إعادة محاولة بتأخير أسي (2، 4، 8 … حتى 5 دقائق) مع jitter؛ الطلب نفسه يعاد كما هو (الأمان من idempotency).
- الطابور يُرفع بالترتيب؛ الورديات قبل فواتيرها.

**المعرّفات على الخادم**: `sales_invoices.id = client_uuid` نفسه **[قرار تقني]** ⇒ الروابط والمراجع ثابتة بين الجهاز والخادم.

**التنفيذ (T004 Task 6):** التفاصيل والأخطاء في `docs/trd/03-rpc-catalog.md` §7. المرتجعات (`type: 'return'`) لا تُرفع عبر `pos_sync` في هذا الإصدار (تُرفض بـ`type/not_supported`)؛ مرتجع نقطة البيع يتم متصلاً عبر `sales_return_post`.

**التنفيذ على الجهاز (T004 Task 7):** `src/pos/`، كود متصفح فقط لا يستورد كود الخادم ولا Supabase (عنصر `pos-client` في قواعد eslint):
- `local-repository.ts` — قاعدة Dexie `mizan-pos-<companyId>` بمخازن §2، مع فروق: `prices` مفتاحها `[item_unit_id+price_list_id]` (قائمة العميل ثم القائمة الافتراضية)؛ `outbox` مرتّب بعدّاد `meta.outboxSeq` لا بـ`client_uuid` (معرّفات UUIDv7 في الملّي ثانية نفسها غير مرتبة)؛ مفتاح إقفال الوردية في `outbox` هو `close:<shift_client_uuid>` لأن الخادم يرد عليه بمعرّف الوردية. `commitNumbered` يقرأ العدّاد ويحفظ الفاتورة ثم العدّاد في معاملة واحدة.
- `arithmetic.ts` — حساب السطور مطابق لـ`private.sales_doc_lines` (تقريب half-up، توزيع خصم الفاتورة بأكبر باقٍ)، وإلا رفض الخادم بـ`TOTAL_MISMATCH`.
- `client-service.ts` — السلة (باركود عادي ثم ميزان، أرقام عربية، سعر الدولار × السعر مقرّباً بخطوة التقريب)، الخصم فوق `max_discount_pct` للفرع يحتاج `sales.discount.approve` للكاشير أو لمعتمِد تحقق PIN الخاص به، التعليق والاستئناف، الدفع (الباقي النقدي بالجنيه، والدفع بالدولار باقيه `round_to_step(USD × rate − الباقي)`)، فحص الآجل (`canSellOnCredit`: الرصيد المحفوظ + فواتير الجهاز الآجلة غير المرفوعة أو المرفوعة بعد لقطة الرصيد)، والوردية وحركات الدرج والإقفال بـ`expected_cash` محلي. البيع يتوقف بعد 3 أيام من انتهاء الاشتراك.
- `sync-worker.ts` — دفعات ≤ 50 بالترتيب عبر ناقل يُمرَّر من الصفحة (`syncPosBatchAction`)؛ خطأ شبكة ⇒ الطلب نفسه بعد `backoffMs` (2ث مضاعفة حتى 300ث، ±20%)؛ `RATE_LIMITED` ⇒ انتظار `retry_after`؛ `TERMINAL_NOT_ACTIVE` وأخطاء الجلسة والصلاحية ⇒ توقف التشغيل وتبقى المستندات معلّقة؛ تشغيل واحد في كل مرة.
- `events.ts` (`visible` / `online` / `shift_open` بحد 60 ثانية، ولا شيء والصفحة مخفية) و`pin.ts` (bcryptjs، 5 أخطاء ⇒ قفل 5 دقائق لكل عضو، محفوظ في `meta`).
- الخادم: `GET /api/pos/bootstrap?company&terminal` و`GET /api/pos/delta?company&terminal&since` و`syncPosBatchAction({companyId, terminalId, batch})` ⇒ `posService` ⇒ `posRepo` ⇒ RPCs §7 في الكتالوج. الإجراء يتحقق من الغلاف فقط (مفاتيح الدفعة الأربعة و≤ 50 مستنداً)؛ المستندات يتحقق منها `pos_sync` مستنداً مستنداً.

## 6. الوردية بدون اتصال
- فتح/حركات درج/إقفال تُنشأ محلياً بـ `client_uuid` وتُرفع ضمن الدفعات.
- الإقفال المحلي يحسب `expected_cash` من فواتير الوردية المحلية؛ الخادم يعيد الحساب ويسجّل أي اختلاف كتحذير.
- تقرير Z يُطبع محلياً من بيانات الجهاز.

## 7. الأمان على الجهاز
- PIN: `pin_hash` bcrypt بكلفة 10؛ قفل بعد 5 محاولات خاطئة لمدة 5 دقائق **[قرار تقني]**. (ملاحظة: PIN من 4–6 أرقام قابل للتخمين لمن يملك الجهاز وأدوات المطور؛ الخطر مقبول لأن PIN يتحكم في الموافقات المحلية فقط، وكل موافقة تُراجع في التدقيق، والخادم يتحقق من صلاحية العضو.)
- تسجيل الخروج من Supabase أو إلغاء اعتماد الجهاز ⇒ مسح قاعدة IndexedDB **بعد** رفع الطابور (مع تحذير إن بقيت مستندات غير مرفوعة).
- انتهاء الاشتراك: إنشاء الفواتير يتوقف عندما `now > subscriptionEndsAt + 3 أيام` (PRD 01 §6).
- لا تُخزّن التكلفة أو بيانات الأرباح على الجهاز.

## 8. باركود الميزان (منطق مشترك)
```
input: 13 رقماً، يبدأ بأحد البادئات المهيأة
prefix(2) | scale_code(N=5) | value(5) | check(1)
value: weight_grams ⇒ qty = value / 1000 (كغ)  |  price ⇒ amount = value / 10^decimals
```
- يُنفّذ في `src/lib/pos/scale-barcode.ts` وفي `public.scale_barcode_parse` مع **نفس جدول حالات الاختبار** للطرفين.

## 9. الطباعة
- قالب HTML/CSS لكل مقاس (`@page { size: 80mm auto; margin: 0 }`) داخل `iframe` مخفي ثم `print()`.
- QR في الإيصال: رابط `share/<token>`؛ بدون اتصال يُنشئ الجهاز الرمز محلياً (32 بايت عشوائية) ويرسله مع الفاتورة فيُسجّل في `share_links` عند المزامنة ⇒ الرابط يعمل بعد الرفع **[قرار تقني]**. (يُعدّل PRD 04 §6: بدون اتصال يمكن إرسال الرابط أيضاً، ويعمل بعد المزامنة.)

**التنفيذ (T004 Task 8):**
- **الصفحة** `src/app/pos/[terminalId]/page.tsx`: صفحة عميل تُحمَّل بلا عرض على الخادم (`next/dynamic` مع `ssr: false`)، فكل ما تعرضه من IndexedDB. الشركة تُؤخذ من `?company=` أول مرة وتُحفظ في `localStorage` لكل جهاز، فتعمل إعادة التحميل بدون اتصال بالرابط نفسه.
- **من يبيع**: شاشة اختيار الكاشير من المستخدمين المحفوظين على الجهاز ممن لهم `pin_hash` وإذن `pos.use`، وتبدأ على عضو الجلسة الحالية (`me` يضيفه `GET /api/pos/bootstrap`)، والتحقق بـ`pin.verify` بدون اتصال. الكاشير المختار يبقى في `sessionStorage` للتبويب، وزر «تبديل الكاشير» يعيد الشاشة.
- **الشاشة** (`src/features/pos/components/{PosApp,PosTill,PosDialogs}.tsx` على مكونات `src/components/ui/Pos.tsx` الجديدة): خانة المسح دائمة التركيز (باركود ثم رمز الصنف ثم الاسم)، أزرار سريعة، جدول السطور (تعديل الكمية، سعر يدوي لصنف بلا سعر، حذف)، المطلوب بخط كبير، والاختصارات F1 بحث، F2 عميل، F4 خصم، F8 تعليق، F12 دفع. الدفع: نقد (فارغ = المبلغ بالضبط)، بنكك برقم العملية، دولار نقداً، والباقي آجلاً لعميل مختار؛ مختلط بجمعها. خصم فوق حد الفرع ⇒ حوار «موافقة المشرف» (`ApprovalDialog`) بأول مشرف محفوظ يملك `sales.discount.approve` ورمزه يُتحقق منه على الجهاز. لا تظهر التكلفة في أي مكان (ولا تصل إلى الجهاز أصلاً).
- **شريط الاتصال** (`ConnectionBar`): «متصل» / «متصل — تُرفع N فاتورة» / «بدون اتصال — N فاتورة في الانتظار» / المستندات المرفوضة. `src/pos/terminal.ts` يدير التحميل الأول (وإعادته بعد 7 أيام)، وdelta عند الأحداث (§3)، والرفع بعد كل بيعة وعند حدث `online`؛ انتظار إعادة المحاولة ينتهي فوراً عند عودة الشبكة.
- **الطباعة** `src/pos/print/`: قوالب نصية HTML لا مكونات React (`receipt80.ts`، `receipt58.ts`، `a4.ts` على `receipt-core.ts`، وتقرير Z في `z.ts`) لأنها تُكتب في `iframe` مخفي (`print-frame.ts`) مستقل عن أنماط الشاشة؛ كل نص مُهرّب، والأرقام لاتينية لأن خطوط الطابعات الحرارية قد تخلو من الأرقام العربية، وQR برمجي (`uqr`) لرابط `share/<token>`. المقاس من الإعداد `receipt_width` (58، وإلا 80). الطباعة تلقائية بعد حفظ البيعة، وزر «أعد طباعة آخر إيصال».
- **الوردية**: حوار فتح الوردية يظهر حين لا توجد وردية مفتوحة على الجهاز؛ «إيداع أو سحب»؛ «إقفال الوردية» يعرض تقرير Z المحلي (`src/pos/z-report.ts`: الفواتير، المبيعات حسب طريقة الدفع والنقد صافٍ من الباقي، الإيداعات والسحوبات، المتوقع والمعدود والفرق) ويطبعه.
- **العمل بدون اتصال** (`src/sw.ts` عبر `@serwist/turbopack`، يُخدم من `/serwist/sw.js` بنطاق `/pos/` فقط): ملفات `/_next/static` (السكربتات والأنماط والخطوط) في precache؛ صفحة نقطة البيع NetworkFirst ومفتاحها المسار دون الاستعلام، وتُخزّن فور فتحها متصلاً؛ لا يُخزّن أي رد API ولا أي صفحة أخرى. `src/sw.ts` مستثنى من `tsconfig.json` ويُفحص بـ`tsconfig.sw.json` (مكتبة webworker).
- الاختبار: `e2e/pos-offline.spec.ts` (قاعدة حقيقية): بيع ثم إعادة تحميل بدون اتصال و20 بيعة ⇒ «20 فاتورة في الانتظار» ⇒ عودة الاتصال ⇒ «متصل» و21 فاتورة على الخادم بلا تكرار؛ إضافة صنف بالمسح < 100 ms؛ لا تكلفة في الشاشة ولا في أي رد؛ خصم فوق الحد ⇒ موافقة المشرف؛ الإيصال 80 ملم مع رقمه وQR.

## 10. حالات الاختبار الإلزامية (Playwright + pgTAP)
1. بيع 500 فاتورة بدون اتصال ثم الاتصال ⇒ 500 فاتورة مرحّلة، صفر تكرار.
2. قطع الشبكة بعد إرسال الطلب وقبل استلام الرد ⇒ إعادة الإرسال ⇒ `duplicate` ولا تكرار.
3. جهازان بدون اتصال يبيعان آخر قطعة ⇒ مع `allow_negative_stock` مفعّلاً: الاثنتان تُرحّلان، الرصيد −1، تحذير `NEGATIVE_STOCK`؛ مع الإعداد موقوفاً: الأولى تُرحّل والثانية `rejected` بـ`INSUFFICIENT_STOCK` + `sync_issue`، الرصيد 0.
4. صنف أُوقف بعد إنشاء الفاتورة على الجهاز ⇒ `rejected` + `sync_issue`، باقي الدفعة تُرحّل.
5. إعادة تحميل الصفحة بدون شبكة ⇒ شاشة البيع تعمل والطابور محفوظ.
6. فاتورة بتاريخ فترة أُقفلت ⇒ تُرحّل في أول يوم مفتوح مع تحذير.
