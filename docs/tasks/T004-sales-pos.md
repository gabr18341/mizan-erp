# T004 — المبيعات ونقطة البيع: خطة التنفيذ

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** عملاء بحدود ائتمان، فواتير ومرتجعات وتحصيل بأكثر من طريقة دفع، روابط واتساب عامة، نقطة بيع PWA تعمل بدون اتصال وتزامن بلا تكرار، ولوحة المالك وتقارير المبيعات.

**Architecture:** ترحيل الفاتورة في RPC واحدة: أقفال الأصناف ← FEFO ← حركات (T003) ← قيد (T002) ← دفعات ← تدقيق. نقطة البيع: مستودع محلي Dexie + طابور، والمزامنة عبر Action `syncPosBatch` ← `pos_sync` (idempotent على `client_uuid` = `sales_invoices.id`). تحديث بيانات الجهاز عند الأحداث فقط.

**Tech Stack:** كما في T001، + Dexie، Serwist، `uuid` (v7)، `bcryptjs` (التحقق من PIN محلياً)، `qrcode`، `JsBarcode`.

**Spec:** `docs/prd/04-sales-pos.md`، `docs/prd/07-reports.md` §3–4، `docs/trd/04-pos-offline.md`، `docs/trd/03` §6–7، `docs/trd/08` §4، `docs/database.md` §4 و§7.

## Global Constraints

- كل ما في T001–T003 Global Constraints.
- `pos_sync`: ≤ 50 مستنداً في الطلب، مرتبة زمنياً؛ كل مستند في معاملة فرعية (`begin … exception … end`)؛ `client_uuid` موجود ⇒ `{status:'duplicate', id, number}`.
- رقم فاتورة الجهاز `<terminal.code>-<000045>` (6 خانات)؛ فريد `(company_id, terminal_id, number)`.
- السعر في فاتورة الجهاز يُقبل كما هو؛ خصم فوق حد الكاشير دون موافقة صالحة ⇒ تُقبل الفاتورة وتُفتح `sync_issue` بـ `DISCOUNT_UNAPPROVED`.
- تحديث الجهاز (`pos_delta` + سعر الصرف) عند: فتح الوردية، حدث `online`، `visibilitychange→visible`؛ حد أدنى 60 ثانية بين طلبين؛ لا استطلاع دوري؛ لا Realtime.
- انتهاء الاشتراك: الجهاز يوقف إنشاء الفواتير بعد `subscriptionEndsAt + 3 أيام`.
- رمز الرابط العام: 32 بايت عشوائية base64url؛ `public_document_view` لـ `anon` فقط بهذا الرمز، حد 120/دقيقة لكل رمز.
- واتساب: `https://wa.me/<2499…>?text=…` بعد `normalizeSudanPhone`.

## Carries from T003 (inventory, final fix wave) — binding for this task

- **قيود التكلفة قيد منفصل عن الإيراد:** ترحيل البيع (فاتورة أو نقطة بيع أو مرتجع) يكتب أرجل التكلفة (`cogs` مدين / `inventory` دائن، بالضبط `cost_amount` الذي يعيده `private.apply_stock_move`) في **قيد مستقل** عن قيد الإيراد والتحصيل. قيد التكلفة على حسابات حساسة (`is_cost_sensitive`) فيُحجب عمّن لا يملك `inventory.cost.view` (R20/R25)؛ لو جُمعت الأرجل في قيد الإيراد لحُجبت الفاتورة كلها عن الكاشير أو تسرّبت التكلفة إليه.
- **البيع بلا اتصال والرصيد السالب:** `allow_negative_stock` إعداد للشركة (O10، المالك وحده يغيّره). حين يكون `false` تُرفض بيعة نقطة البيع التي تنقص الرصيد تحت الصفر بـ`INSUFFICIENT_STOCK` عند المزامنة (`pos_sync` ⇒ `rejected` + `sync_issue`، لا تُحذف من الجهاز)، ولا تُرحّل بالسالب؛ حين يكون `true` (أو غائباً) يبقى السلوك القديم (`NEGATIVE_STOCK` تحذير). انظر TRD 04 §4 و§10.
- **وضع الوزن:** قيمة الميزان في ملصق الوزن بالكيلو فقط وبثلاث خانات عشرية (جرامات)؛ الصنف الموزون في وحدته الأساسية يقبل حتى 3 خانات ولو كانت الوحدة لا تقبل الكسور (O22).
- **البيع الملغى في تقرير الأصناف الراكدة:** بيعة أُلغيت (void) تُعدّ بيعاً لتقرير الأصناف الراكدة (آخر حركة `sale` تبقى، والإلغاء حركة عكسية لا تمحوها)؛ اكتب ذلك في التقرير ولا تحذف حركة البيع.
- **الموافقات:** كل موافقة جديدة (خصم فوق الحد، تعديل سعر، إلغاء) تستخدم `approval_request_v2` بسياق `{type, id, reason}` يطابق ما يمرّره المستهلك إلى `private.verify_approval(..., p_context)`؛ `approval_request` بلا سياق إرث لا يُستعمل في مستهلك جديد (Task AP، R34). ويوجد اختبار ثابت (pgTAP `test_apc_10`) يفشل إن استدعت دالة `verify_approval` بلا سياق: أضف دالتك إلى قائمته عند إضافتها.
- **ثابت الكسور (R54):** رصيد الصنف يطيع دائماً قاعدة وحدته الأساسية (عدد صحيح إن كانت لا تقبل الكسور؛ والموزون حتى 3 خانات). كل مسار كمية في المبيعات والمرتجعات والمشتريات يستدعي `private.qty_fraction_check(company, item, unit, qty, factor)` لكل سطر قبل الترحيل ويعيد `{line, field, code}` (`fraction_not_allowed` / `fraction_base_qty`) داخل `VALIDATION_FAILED`. انتبه (M-13): الدالة تأخذ صف الوحدة `for share`؛ لا تستدعِها لكل سطر بيع في نقطة البيع على صف وحدة ساخن دون قياس ضغط MultiXact — اجمع الوحدات المميزة للدفعة أولاً.
- **هوية الصنف المخزنية:** `item_upsert` يرفض تغيير الوحدة الأساسية أو `track_batches` أو إلغاء `is_weighed` أو تحويل النوع من `stock` ما دام للصنف حركات (`IN_USE has_moves`) **أو مستند مفتوح** (`IN_USE {reason:'open_documents', documents}`: تحويل مسودة أو مرسل، إتلاف مسودة، جرد مفتوح). فواتير المبيعات والمشتريات المسودة والمعلّقة في هذه المهمة مستندات مفتوحة أيضاً: أضفها إلى قائمة `open_documents` في `item_upsert` (migration جديدة تعيد تعريفها)، واقرأ صف الصنف `for key share` عند حفظ السطر كما تفعل مستندات المخزون.
- **الباركود:** `item_barcodes.barcode` أحرف ASCII مطبوعة فقط (U+0021–U+007E)؛ الماسح يرسل ASCII، فطبّع الأرقام العربية في خانة البحث قبل `item_lookup` ولا تخزّنها.

## Review Focus

1. **ساعة الجهاز خاطئة** (تاريخ فاتورة في المستقبل) ⇒ إذا `client_created_at > now() + 1 day` يُستخدم تاريخ الخادم مع تحذير `CLOCK_SKEW` (Task 6).
2. **نقر مزدوج على «اعتمد البيع»** ⇒ `sales_invoice_post` يقفل المستند `for update` والثاني يعيد `DOCUMENT_NOT_DRAFT` والواجهة تتجاهله بهدوء (Task 2).
3. **بيع آجل بدون اتصال يتجاوز الحد بعد احتساب فواتير الجهاز غير المرفوعة** ⇒ الجهاز يرفض الآجل ويعرض الدفع النقدي (Task 7).
4. **دفع نقدي بالدولار وباقٍ بالجنيه** ⇒ الباقي `round_to_step(USD × rate − total)` ويُسجّل في صندوق الدولار (Task 2، Task 7).
5. **تخمين رموز الروابط العامة** ⇒ رمز خاطئ يعيد `NOT_FOUND` بنفس الزمن تقريباً، والحد لكل IP في Vercel Firewall (Task 5).

---

## File Structure

```
supabase/migrations/
  20270112000001_sales_customers.sql
  20270112000002_sales_invoices.sql          # + quotes, document_payments, line_batches
  20270112000003_sales_returns.sql
  20270112000004_sales_receipts.sql
  20270112000005_sales_share_links.sql
  20270112000006_pos_server.sql              # shifts, cash movements, quick buttons, sync tables, bootstrap/delta/sync
  20270112000007_sales_reports_dashboard.sql
supabase/tests/sales/*.test.sql, supabase/tests/pos/*.test.sql
src/features/sales/*, src/features/pos/{actions,service,repository}.ts
src/pos/{local-repository.ts, client-service.ts, sync-worker.ts, events.ts, pin.ts, print/*}
src/app/pos/[terminalId]/page.tsx, src/app/share/[token]/page.tsx
src/app/(app)/[companyId]/{page.tsx (dashboard), sales/*}
src/app/api/pos/{bootstrap,delta}/route.ts, src/app/api/sales/*/route.ts
src/lib/whatsapp.ts, src/sw.ts (Serwist)
e2e/sales.spec.ts, e2e/pos-offline.spec.ts
```

---

### Task 1: العملاء والائتمان

**Files:** `…000001_sales_customers.sql`، `tests/sales/customers.test.sql`

**Interfaces:**
- Produces: `customers, customer_branches`؛ `customer_upsert(p_company_id, p_customer jsonb)`, `customer_deactivate` (`sales.customers.manage`)؛ `customer_statement(p_company_id, p_customer_id, p_from date, p_to date) returns jsonb` (من `journal_lines` بـ `party_type='customer'`)؛ `private.customer_balance(p_company uuid, p_customer uuid) returns numeric` (بعملة حساب العميل)؛ `private.check_credit(p_company, p_customer, p_new_amount) returns jsonb {ok, limit, balance, overdue}`.
- Modifies: onboarding ينشئ «عميل نقدي» (`is_cash_customer=true`).

- [ ] **Step 1: اختبارات:** حد 100,000 ورصيد 90,000 و`check_credit(20,000)` ⇒ `ok=false`؛ فاتورة متأخرة عن `payment_terms_days` ⇒ `overdue=true`؛ العميل النقدي لا يُعطّل؛ عميل مقيّد بفرع لا يظهر لكاشير فرع آخر.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(sales): customers and credit checks`.

### Task 2: فواتير المبيعات وعروض الأسعار

**Files:** `…000002_sales_invoices.sql`، `tests/sales/invoices.test.sql`

**Interfaces:**
- Produces: `sales_quotes(+lines), sales_invoices, sales_invoice_lines, sales_invoice_line_batches, document_payments`.
- Produces RPC:
  - `sales_invoice_save_draft(p_company_id, p_invoice jsonb) returns jsonb` — يحسب السطور بـ `compute_tax` ويعيد الإجماليات.
  - `sales_invoice_post(p_company_id, p_invoice_id, p_approval jsonb default null) returns jsonb` — `sales.invoice.post`؛ `for update` على الفاتورة ⇒ غير مسودة: `DOCUMENT_NOT_DRAFT`؛ `assert_period_open`؛ خصم سطر/فاتورة فوق `branches.settings.max_discount_pct` ⇒ `APPROVAL_REQUIRED` ما لم تتحقق `verify_approval(...,'sales.discount.approve')`؛ ائتمان ⇒ `CREDIT_LIMIT_EXCEEDED` ما لم `sales.credit.override`؛ `lock_items` ← `allocate_fefo` ← `apply_stock_move`؛ ترقيم `INV`؛ قيد: العملاء/الصندوق/البنك مدين، المبيعات والضريبة دائن، تكلفة البضاعة مدين / المخزون دائن؛ الدفعات `{method in ('cash','bank','credit','cash_usd'), amount, currency, cash_account_id?, reference?, attachment_path?}`، والمجموع = الإجمالي.
  - `sales_invoice_cancel(p_company_id, p_invoice_id, p_reason)` — `sales.invoice.cancel`؛ قيد عكسي وحركات عكسية.
  - `sales_quote_save`, `sales_quote_to_invoice(p_company_id, p_quote_id) returns uuid` (مسودة فاتورة).

- [ ] **Step 1: اختبارات:** فاتورة نقدية بصنفين ⇒ مخزون نقص، قيد متوازن، `balance_due=0`؛ آجل يتجاوز الحد ⇒ `CREDIT_LIMIT_EXCEEDED`، ومع موافقة مشرف بإذن ⇒ يُرحّل ويُسجّل `approved_by`؛ استدعاءان متزامنان لنفس الفاتورة ⇒ واحد ينجح والآخر `DOCUMENT_NOT_DRAFT` (Review Focus 2)؛ دفعة `cash_usd` بـ USD 10 وسعر 2650 لإجمالي 25,000 ⇒ باقٍ 1,500 وقيد يدخل صندوق الدولار (Review Focus 4)؛ إلغاء ⇒ أرصدة كما قبل البيع؛ فاتورة لعميل دولاري بالدولار ⇒ `total_base = round_money(total × rate)`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(sales): invoices, quotes and payments`.

### Task 3: مرتجعات المبيعات

**Files:** `…000003_sales_returns.sql`، `tests/sales/returns.test.sql`

**Interfaces:**
- Produces: `sales_returns, sales_return_lines`؛ `sales_return_post(p_company_id, p_return jsonb, p_approval jsonb default null)` — `sales.return.post`؛ بفاتورة أصلية: الكمية ≤ (المباع − المرتجع سابقاً) لكل سطر، ويعود المخزون لتشغيلات السطر الأصلي بتكلفته الأصلية؛ بدون فاتورة: يحتاج موافقة؛ قيد عكسي للمبيعات والتكلفة؛ الرد نقداً أو تخفيض رصيد العميل.

- [ ] **Step 1: اختبارات:** إرجاع 2 من 5 ثم 4 ⇒ `VALIDATION_FAILED {field:'qty'}`؛ التشغيلة الأصلية تستعيد الكمية؛ تكلفة المرتجع = تكلفة البيع الأصلية.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(sales): sales returns`.

### Task 4: التحصيل والديون

**Files:** `…000004_sales_receipts.sql`، `tests/sales/receipts.test.sql`

**Interfaces:**
- Consumes: `private.allocate_settlement` (T002 Task 5).
- Produces: `customer_receipt_post(p_company_id, p_receipt jsonb {customer_id, cash_account_id, amount, currency, reference?, attachment_path?, allocations?:[{invoice_id, amount}]})` — `sales.receipt.post`؛ بلا تخصيص ⇒ الأقدم أولاً؛ يحدّث `paid_amount/balance_due`؛ فرق العملة لفاتورة دولارية.
- Produces: `report_ar_aging(p_company_id, p_filters)` بأعمار 0–30/31–60/61–90/90+.

- [ ] **Step 1: اختبارات:** تحصيل 150,000 لفاتورتين (100k ثم 80k) ⇒ الأولى مسددة والثانية 30k متبقية؛ فاتورة USD 100 بسعر 2500 تُحصّل بسعر 2700 ⇒ قيد فرق عملة 20,000؛ الأعمار تتطابق مع كشف الحساب.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(sales): receipts, allocation and ar aging`.

### Task 5: الروابط العامة وواتساب

**Files:** `…000005_sales_share_links.sql`، `tests/sales/share_links.test.sql`، `src/lib/whatsapp.ts` (+ test)، `src/app/share/[token]/page.tsx`

**Interfaces:**
- Produces: `share_links`؛ `share_link_create(p_company_id, p_doc_type text, p_doc_id uuid) returns text` (إذن قراءة المستند)، `share_link_revoke`؛ `private.register_share_token(...)` يُستخدم في المزامنة لرمز أنشأه الجهاز؛ `public_document_view(p_token text) returns jsonb` — `anon` فقط؛ يعيد المستند واحداً للعرض (الرأس، السطور، الإجماليات، بيانات الفرع والشعار) دون أي معرفات داخلية أخرى؛ رمز ملغى/مجهول ⇒ `NOT_FOUND`.
- Produces TS: `normalizeSudanPhone(s: string): string | null` (`0912345678` ⇒ `249912345678`، `+249 91 234 5678` ⇒ نفسه، طول خاطئ ⇒ `null`)؛ `whatsappLink(phone, text): string | null`؛ `renderTemplate(tpl, vars)` للمتغيرات `{customer_name} {number} {total} {link}`.

- [ ] **Step 1: اختبارات:** `anon` لا يستطيع `select` من `share_links`؛ رمز صحيح ⇒ المستند؛ ملغى ⇒ `NOT_FOUND`؛ الرد لا يحتوي `company_id` ولا `cost`؛ 121 طلباً لنفس الرمز في دقيقة ⇒ `RATE_LIMITED` (Review Focus 5)؛ حالات `normalizeSudanPhone` أعلاه.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(sales): public share links and whatsapp`.

### Task 6: نقطة البيع على الخادم

**Files:** `…000006_pos_server.sql`، `tests/pos/{bootstrap_delta,sync,shifts}.test.sql`

**Interfaces:**
- Produces: `pos_shifts, pos_cash_movements, pos_quick_buttons, sync_batches, sync_issues`.
- Produces RPC (`pos.use` + جهاز `active` تابع لفرع العضو، وإلا `TERMINAL_NOT_ACTIVE`):
  - `pos_bootstrap(p_company_id, p_terminal_id) returns jsonb` — الأصناف والوحدات والباركود وأسعار الفرع والضرائب وسعر الصرف وأرصدة المخزن الافتراضي والتشغيلات والعملاء المسموح لهم بالآجل وأرصدتهم والمستخدمون المخوّلون مع `pin_hash` وإعدادات الفرع والطباعة وباركود الميزان و`subscription_ends_at` و`server_time`؛ بلا تكلفة. حد 6/ساعة.
  - `pos_delta(p_company_id, p_terminal_id, p_since timestamptz) returns jsonb` — الصفوف المتغيرة منذ `p_since` + المحذوفة منطقياً + **سعر الصرف الحالي** + حالات `sync_issues` المحلولة للجهاز.
  - `pos_sync(p_company_id, p_terminal_id, p_batch jsonb) returns jsonb` — كما في TRD 04 §5: ورديات ← حركات درج ← فواتير/مرتجعات ← إقفالات؛ `sales_invoices.id = client_uuid`؛ تاريخ الترحيل: `client_created_at::date` أو `first_open_date` مع `POSTED_IN_LATER_PERIOD`، و`CLOCK_SKEW` إذا كان أبعد من يوم في المستقبل (Review Focus 1)؛ يسجّل رمز المشاركة المرسل؛ حد 30/دقيقة للجهاز.
  - `pos_shift_open`, `pos_shift_close` (المسار المتصل).
  - `sync_issue_resolve(p_company_id, p_issue_id, p_action in ('retry','discard'), p_payload jsonb default null)` — `pos.sync.resolve`.

- [ ] **Step 1: اختبارات (TRD 04 §10):** 500 فاتورة في 10 دفعات ⇒ 500 مرحّلة، 0 تكرار؛ نفس الدفعة مرتين ⇒ كلها `duplicate` وعدد القيود ثابت؛ جهازان يبيعان آخر قطعة ⇒ رصيد −1 و`NEGATIVE_STOCK`؛ صنف معطّل ⇒ تلك الفاتورة `rejected` + `sync_issue` والبقية `posted`؛ فترة مقفلة ⇒ أول يوم مفتوح؛ خصم فوق الحد بلا موافقة ⇒ `posted` + `sync_issue` `DISCOUNT_UNAPPROVED`؛ جهاز `revoked` ⇒ `TERMINAL_NOT_ACTIVE`؛ `pos_delta` بعد `exchange_rate_set` يحمل السعر الجديد؛ `pos_bootstrap` لا يحتوي أي حقل تكلفة؛ إقفال وردية يحسب `expected_cash` ويرحّل الفرق لـ `cash_over_short`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(pos): server bootstrap, delta and idempotent sync`.

### Task 7: نقطة البيع على الجهاز (المنطق)

**Files:** `src/pos/{local-repository.ts, client-service.ts, sync-worker.ts, events.ts, pin.ts}`، `src/features/pos/{actions.ts,service.ts,repository.ts}`، `src/app/api/pos/{bootstrap,delta}/route.ts`، اختبارات Vitest (`fake-indexeddb`) لكل ملف

**Interfaces:**
- Produces:
  - `openPosDb(companyId): PosDb` — مخازن TRD 04 §2 بـ Dexie، `schemaVersion = 1`.
  - `posClient.addByBarcode(code): Line | null` (باركود عادي ثم ميزان)، `setQty`, `applyDiscount(lineId|null, pct, approval?)`, `hold()`, `resume(id)`, `checkout(payments): PosInvoice` — يحفظ الفاتورة والعدّاد في **معاملة Dexie واحدة** ثم يطبع.
  - `posClient.canSellOnCredit(customerId, amount): {ok: boolean; reason?: 'LIMIT' | 'NOT_CACHED'}` — الرصيد المحفوظ + فواتير الجهاز غير المرفوعة (Review Focus 3).
  - `syncWorker.run()` — دفعات ≤ 50 بالترتيب، تأخير أسي 2/4/8…/300 ثانية مع jitter، يحترم `retry_after`، لا يحذف إلا بعد `posted|duplicate`.
  - `events.onRefreshTrigger(cb)` — `shift_open | online | visible`، مع حد 60 ثانية.
  - `pin.verify(memberId, pin): boolean` — bcryptjs؛ 5 أخطاء ⇒ قفل 5 دقائق محلياً.
  - Server Action `syncPosBatchAction(terminalId, batch)` ← `posService.sync` ← `posRepo.sync`.

- [ ] **Step 1: اختبارات Vitest:** checkout ثم فشل الحفظ ⇒ العدّاد لا يتقدم؛ رقمان متتاليان بلا فجوة؛ باقي الدولار (Review Focus 4)؛ آجل يتجاوز الحد بعد فاتورتين غير مرفوعتين ⇒ `LIMIT`؛ المحرك يعيد نفس الطلب بعد خطأ شبكة ولا يكرر عند `duplicate`؛ حدثان `visible` خلال 30 ثانية ⇒ طلب delta واحد؛ PIN خاطئ 5 مرات ⇒ مقفل.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(pos): offline client store, checkout and sync worker`.

### Task 8: واجهة نقطة البيع والطباعة

**Files:** `src/app/pos/[terminalId]/page.tsx` (Client بالكامل)، `src/pos/print/{receipt80,receipt58,a4}.tsx`، `src/sw.ts`، `e2e/pos-offline.spec.ts`

**Interfaces:**
- Consumes: Task 7.
- Produces: شاشة البيع (PRD 04 §5.2)، شريط الاتصال (`ConnectionBar`)، اختصارات F1 بحث، F2 عميل، F4 خصم، F8 تعليق، F12 دفع؛ حوار PIN؛ فتح/إقفال وردية وتقرير Z محلي؛ طباعة عبر iframe مخفي بقالب 80/58 ملم وQR للرابط؛ Serwist يخزّن `/pos` والخطوط.

- [ ] **Step 1: Playwright:** `context.setOffline(true)` ثم إعادة تحميل `/pos/<id>` ⇒ الشاشة تعمل؛ 20 بيعة بدون اتصال ⇒ «20 فاتورة في الانتظار»؛ إعادة الاتصال ⇒ تُرفع ويصبح العدد 0 وتظهر في قائمة الفواتير على الخادم بلا تكرار؛ إضافة صنف بالباركود تظهر في < 100ms (قياس `performance.now`)؛ الكاشير لا يرى التكلفة؛ خصم فوق الحد يفتح حوار PIN؛ الطباعة تفتح حوار الطباعة بقالب 80 ملم.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS + لقطات → **Step 5:** Commit `feat(pos): pos ui, printing and offline shell`.

### Task 9: واجهة المبيعات ولوحة المالك والتقارير

**Files:** `…000007_sales_reports_dashboard.sql`، `tests/sales/reports.test.sql`، `src/features/sales/*`، صفحات `sales/*` واللوحة، `e2e/sales.spec.ts`

**Interfaces:**
- Produces تقارير: `report_owner_dashboard(p_company_id, p_filters)` ⇒ `{sales_today, receivables, low_stock_count, net_profit_month?, cash_balances, payables, expiring_count, branch_sales[], recent[], alerts[]}` (الربح فقط بإذن `reports.profit.view`)؛ `report_sales_summary` (حسب اليوم/الفرع/الكاشير/الصنف/التصنيف/العميل/طريقة الدفع)، `report_item_profitability` (`reports.profit.view`)، `report_shift_z`.
- Produces UI: لوحة المالك موبايل أولاً بالأرقام الثلاثة (`KpiCard`)، فاتورة المبيعات (Field، LedgerTable، دفعات متعددة، مرفق بنكك)، المرتجعات، التحصيل، «الديون» مع زر تذكير واتساب، كشف الحساب وإرساله، صفحة `/share/[token]` بقالب A4 بلغة واحدة أو اثنتين.

- [x] **Step 1: اختبارات:** pgTAP: `sales_today` = مجموع فواتير اليوم المرحّلة − المرتجعات؛ `net_profit_month` = صافي الدخل في `report_income_statement` للفترة نفسها. Playwright: المالك على 390px يرى الأرقام الثلاثة أولاً؛ فاتورة آجل ⇒ تظهر في «الديون» ⇒ زر واتساب يفتح `wa.me/2499…` برسالة فيها الرابط؛ فتح الرابط بلا جلسة يعرض الفاتورة فقط؛ نقر مزدوج على «اعتمد البيع» ⇒ فاتورة واحدة.
- [x] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS + لقطات → **Step 5:** `graphify update .` وCommit `feat(sales): sales ui, owner dashboard and reports`.
- **ملاحظة التنفيذ:** «اعتمد البيع» حفظ مسودة ثم ترحيل بمعرّف طلب واحد: الضغطة الثانية تعيد المسودة نفسها (أو المرحّلة) و`DOCUMENT_NOT_DRAFT {status:'posted'}` يُعامل نجاحاً، فالنقر المزدوج فاتورة واحدة. المرتجع يُرسل مبلغ الرد المحسوب في الواجهة، وعند `payments/sum_mismatch` لدفعة واحدة تُعاد المحاولة مرة بإجمالي الخادم. رابط المشاركة `?lang=both` يعرض كل العناوين بالعربية والإنجليزية وأسماء الأصناف باللغتين إن وُجد الاسم الإنجليزي. الصفحات: `/[companyId]` (اللوحة)، `sales`، `sales/new`، `sales/invoices[/id[/return]]`، `sales/collect`، `sales/debts`، `sales/customers/[id]/statement`، `sales/reports`.

---

## معيار قبول المرحلة

معايير PRD 04 §8 وPRD 07 §10 (البندان الأولان) اختبارات خضراء، وكل حالات TRD 04 §10 تمر.
