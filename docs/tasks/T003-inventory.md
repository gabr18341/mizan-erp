# T003 — الأصناف والمخازن: خطة التنفيذ

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** أصناف بوحدات متعددة وباركود وأصناف موزونة وتشغيلات وصلاحية، قوائم أسعار بالجنيه أو مربوطة بالدولار، حركات مخزون وأرصدة دقيقة بتكلفة متوسط مرجّح، تحويل بين المخازن، جرد، إتلاف، استيراد، وتقارير المخزون.

**Architecture:** كل حركة عبر `private.apply_stock_move` داخل معاملة المستند: حركة + رصيد + تكلفة + قيد عبر `private.post_journal` (T002). الأقفال على الأصناف بترتيب `item_id` تصاعدياً.

**Tech Stack:** كما في T001.

**Spec:** `docs/prd/03-inventory.md`، `docs/trd/02` §2، `docs/trd/03` §5، `docs/trd/04` §8، `docs/database.md` §3.

## Global Constraints

- كل ما في T001 وT002 Global Constraints.
- الكميات `numeric(20,6)` وتُخزّن دائماً بالوحدة الأساسية: `base_qty = qty × item_units.factor`.
- التكلفة **متوسط مرجّح على مستوى الشركة** (كل مخازنها بما فيها الانتقالي) بالجنيه، في `item_costs`؛ لا يراها إلا من يملك `inventory.cost.view`.
- المخزون السالب مسموح مع تحذير `NEGATIVE_STOCK` (D2).
- FEFO للأصناف المتتبعة؛ التشغيلة المنتهية: تحذير `EXPIRED_BATCH` افتراضياً (قابل للإعداد `companies.settings.expired_batch_policy in ('warn','block')`).
- باركود الميزان: EAN-13، البادئات الافتراضية `20`–`29`، رمز الصنف 5 خانات، القيمة 5 خانات (`weight` بالجرام أو `price` بخانتين عشريتين)، قابلة للإعداد في `companies.settings.scale_barcode`.
- الباركود الداخلي المولّد: EAN-13 بالبادئة `04` (نطاق GS1 للاستخدام الداخلي) لئلا يتعارض مع بادئات الميزان.
- سعر الصنف المربوط بالدولار يُحسب: `round_to_step(price_usd × current_rate, companies.settings.price_rounding_step)`.

## Review Focus

1. **بيع آخر قطعة من جهازين في نفس اللحظة** ⇒ لا جمود (deadlock) ولا رصيد خاطئ؛ الرصيد −1 مع تحذير (Task 3).
2. **استلام بعد رصيد سالب** ⇒ التكلفة تُصحّح بقيد فرق تكلفة لا بتغيير صامت للمتوسط (Task 3).
3. **نفس الباركود لوحدتين أو صنفين** ⇒ `DUPLICATE {field:'barcode'}` (Task 1).
4. **باركود ميزان بخانة تحقق خاطئة** ⇒ يُرفض في الواجهة ولا يُفسَّر كصنف (Task 2).
5. **استلام جزئي للتحويل ثم محاولة استلام ثانية** ⇒ `DOCUMENT_NOT_DRAFT`؛ الفرق يُسجّل نقصاً عند الاستلام الأول (Task 5).

---

## File Structure

```
supabase/migrations/
  20261229000001_inv_catalog.sql          # تصنيفات، وحدات، أصناف، باركود، قوائم أسعار
  20261229000002_inv_scale_barcode.sql
  20261229000003_inv_stock_engine.sql      # batches, balances, moves, costs, apply_stock_move, allocate_fefo
  20261229000004_inv_opening_stock.sql
  20261229000005_inv_transfers.sql
  20261229000006_inv_counts.sql
  20261229000007_inv_adjustments.sql
  20261229000008_inv_imports_reports.sql
supabase/tests/inventory/*.test.sql
src/lib/pos/scale-barcode.ts (+ __tests__, vectors.json مشترك مع pgTAP)
src/features/inventory/{actions,service,repository,schemas}.ts + components/*
src/app/(app)/[companyId]/inventory/{items,stock,transfers,counts,adjustments,labels,import}/page.tsx
src/app/api/inventory/{items,lookup,reports/[report]}/route.ts
e2e/inventory.spec.ts
```

---

### Task 1: الكتالوج والأسعار

**Files:** `…000001_inv_catalog.sql`، `tests/inventory/catalog.test.sql`

**Interfaces:**
- Produces: `item_categories, units, items, item_units, item_barcodes, price_lists, item_prices, branch_item_prices` (`database.md` §3)؛ فهرس GIN `pg_trgm` على `items.name_ar`.
- Produces RPC (`inventory.items.manage` / `inventory.prices.manage`):
  - `item_upsert(p_company_id uuid, p_item jsonb) returns jsonb` — payload: `{id?, code, name_ar, name_en?, category_id?, kind, base_unit_id, price_currency, tax_id?, track_batches, is_weighed, scale_code?, expiry_alert_days?, min_stock?, units:[{unit_id, factor, barcodes:[text]}], prices:[{price_list_id, unit_id, price}]}`؛ الوحدة الأساسية factor = 1 إلزامياً؛ تعديل `track_batches` لصنف عليه حركات ⇒ `IN_USE`.
  - `price_list_upsert`, `branch_price_set(p_company_id, p_branch_id, p_price_list_id, p_item_unit_id, p_price numeric|null)` (null يحذف السعر الخاص).
  - `item_prices_bulk_update(p_company_id, p_scope jsonb {category_id?, price_list_id}, p_percent numeric)` — `−90 ≤ percent ≤ 500`.
  - `barcode_generate(p_company_id, p_item_unit_id) returns text` — EAN-13 بالبادئة `04` وخانة تحقق صحيحة وفريد في الشركة.
  - `item_lookup(p_company_id, p_query text, p_branch_id uuid, p_price_list_id uuid default null) returns jsonb` — بحث بالباركود (مطابقة تامة) أو الرمز أو `name_ar % p_query`؛ يعيد السعر بالجنيه بعد سعر الفرع والتحويل والتقريب؛ ≤ 20 نتيجة.
- Modifies: onboarding ينشئ قوائم «قطاعي» (افتراضية) و«جملة»، ووحدات «حبة، كرتونة، كيلو، جرام، لتر» (نفس التوقيع).

- [ ] **Step 1: اختبارات:** صنف بوحدتين (حبة 1، كرتونة 24) وباركودين ⇒ `item_lookup` بباركود الكرتونة يعيد الوحدة الصحيحة؛ باركود مكرر ⇒ `DUPLICATE` (Review Focus 3)؛ صنف USD بسعر 5 وسعر صرف 2650 وخطوة تقريب 50 ⇒ `13250`؛ سعر فرع خاص يتقدم على القائمة؛ `barcode_generate` يمر بفحص خانة EAN-13 ويبدأ بـ `04`؛ رفع 10% لتصنيف ⇒ كل أسعاره ×1.1 مقربة؛ كاشير ⇒ `INSUFFICIENT_PERMISSION`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): catalog, units, barcodes and price lists`.

### Task 2: باركود الميزان (منطق مشترك)

**Files:** `…000002_inv_scale_barcode.sql`، `src/lib/pos/scale-barcode.ts`، `src/lib/pos/__tests__/scale-barcode.test.ts`، `src/lib/pos/scale-vectors.json`، `tests/inventory/scale_barcode.test.sql`

**Interfaces:**
- Produces TS: `parseScaleBarcode(code: string, cfg: ScaleConfig): { scaleCode: string; kind: 'weight' | 'price'; value: string } | null` حيث `ScaleConfig = { prefixes: string[]; itemCodeLength: number; valueKind: 'weight' | 'price'; decimals: number }`.
- Produces SQL: `public.scale_barcode_parse(p_company_id uuid, p_barcode text) returns jsonb` (قراءة فقط، نفس النتيجة).
- `scale-vectors.json` (≥ 12 حالة) يقرؤه الطرفان: `2012345012503` ⇒ `{scaleCode:'12345', kind:'weight', value:'1.250'}`؛ خانة تحقق خاطئة ⇒ `null`؛ بادئة `30` ⇒ `null`؛ طول 12 ⇒ `null`؛ نوع السعر `2312345001500` ⇒ `value:'15.00'`.

- [ ] **Step 1: اختبارات** المتجهات في Vitest وpgTAP (Review Focus 4).
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): shared scale barcode parser`.

### Task 3: محرك المخزون والتكلفة والتشغيلات

**Files:** `…000003_inv_stock_engine.sql`، `tests/inventory/stock_engine.test.sql`

**Interfaces:**
- Produces: `batches, stock_balances (unique nulls not distinct (warehouse_id,item_id,batch_id)), stock_moves, item_costs, item_warehouse_settings`؛ view `v_stock_moves_costed` (`security_invoker`، شرط `inventory.cost.view`).
- Produces: `private.apply_stock_move(p_company uuid, p_branch uuid, p_warehouse uuid, p_item uuid, p_batch uuid, p_base_qty numeric, p_unit_cost_base numeric, p_move_type text, p_source_type text, p_source_id uuid, p_source_line_id uuid, p_at timestamptz) returns jsonb` — يُرجع `{move_id, cost_base, warnings[]}`:
  - وارد: المتوسط الجديد = `(Q×A + q×c)/(Q+q)` حيث Q كمية الشركة قبل الحركة إن كانت ≥ 0؛ إن كانت Q < 0: الجزء `min(q, −Q)` يُحسب بالتكلفة الجديدة ويُنتج قيد فرق تكلفة `(c − A) × min(q,−Q)` بين `inventory_adjust` و`cogs`، والمتبقي يدخل المتوسط (Review Focus 2).
  - صادر: بتكلفة المتوسط الحالية `A`؛ الرصيد قد يصبح سالباً ⇒ تحذير `NEGATIVE_STOCK`.
  - يقفل صف `item_costs` للصنف `for update`.
- Produces: `private.allocate_fefo(p_company uuid, p_warehouse uuid, p_item uuid, p_base_qty numeric, p_at date) returns table(batch_id uuid, base_qty numeric, expired bool)` — أقرب انتهاءً أولاً من الأرصدة الموجبة؛ ما يتبقى يُسند لآخر تشغيلة (سالب).
- Produces: `private.lock_items(p_items uuid[])` — `select … for update` بترتيب تصاعدي؛ يستدعيها كل مستند متعدد الأصناف قبل الحركات.
- القيد المحاسبي للحركة يكتبه المستند المصدر (لا `apply_stock_move`)، عدا قيد فرق التكلفة.

- [ ] **Step 1: اختبارات:** 10 وارد بـ 100 ثم 10 بـ 200 ⇒ المتوسط 150؛ صادر 25 من رصيد 20 ⇒ رصيد −5 وتحذير؛ وارد 10 بـ 180 والمتوسط 150 ⇒ قيد فرق تكلفة 5×30=150 والمتوسط بعده 180 للخمسة الباقية؛ FEFO: تشغيلتان (تنتهي مارس 5، يونيو 10) وبيع 7 ⇒ 5 من مارس و2 من يونيو؛ تشغيلة منتهية ⇒ `expired=true`؛ الثابت: `stock_balances.qty = sum(stock_moves.qty)` لكل مفتاح بعد كل سيناريو؛ معاملتان تقفلان `[A,B]` و`[B,A]` عبر `lock_items` ⇒ لا جمود (Review Focus 1)؛ كاشير يقرأ `item_costs` ⇒ 0 صفوف.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): stock engine with weighted average cost and fefo`.

### Task 4: المخزون الافتتاحي

**Files:** `…000004_inv_opening_stock.sql`، `tests/inventory/opening_stock.test.sql`

**Interfaces:**
- Produces: `opening_stock_validate(p_company_id, p_rows jsonb)`, `opening_stock_apply(p_company_id, p_rows jsonb)` — صف `{warehouse_code, item_code, unit, qty, unit_cost, batch_no?, expiry_date?}`؛ صنف متتبع بلا تشغيلة ⇒ `BATCH_REQUIRED` للصف؛ قيد واحد: `inventory` مدين / `opening_balance` دائن؛ `move_type='opening'`؛ ≤ 5000 صف؛ حد الاستيراد.

- [ ] **Step 1: اختبارات:** 3 صفوف سليمة ⇒ أرصدة وقيمة المخزون = رصيد حساب `inventory`؛ صف خاطئ ⇒ لا شيء يُكتب في apply.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): opening stock import`.

### Task 5: التحويل بين المخازن

**Files:** `…000005_inv_transfers.sql`، `tests/inventory/transfers.test.sql`

**Interfaces:**
- Produces: `stock_transfers, stock_transfer_lines`؛ RPC `stock_transfer_save_draft`, `stock_transfer_send(p_company_id, p_transfer_id)` (صادر من المصدر ← وارد للمخزن الانتقالي، نطاق فرع المصدر)، `stock_transfer_receive(p_company_id, p_transfer_id, p_lines jsonb [{line_id, qty_received, note?}])` (صادر من الانتقالي ← وارد للمستلم بنفس التكلفة؛ النقص ⇒ صادر من الانتقالي `move_type='transfer_loss'` وقيد `inventory_loss`؛ نطاق فرع المستلم)، `stock_transfer_cancel` (مسودة أو مرسل قبل الاستلام ⇒ يعكس). نفس الفرع: `send` يستلم تلقائياً.

- [ ] **Step 1: اختبارات:** إرسال 10 ⇒ المصدر −10، الانتقالي +10، المستلم 0؛ استلام 9 ⇒ المستلم +9، الانتقالي 0، قيد خسارة لواحدة؛ استلام ثانٍ ⇒ `DOCUMENT_NOT_DRAFT` (Review Focus 5)؛ أمين مخزن فرع آخر يستلم ⇒ `BRANCH_OUT_OF_SCOPE`؛ متوسط التكلفة لم يتغير بالتحويل.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): two-step transfers via transit warehouse`.

### Task 6: الجرد

**Files:** `…000006_inv_counts.sql`، `tests/inventory/counts.test.sql`

**Interfaces:**
- Produces: `stock_counts, stock_count_lines`؛ RPC `stock_count_start(p_company_id, p_warehouse_id, p_scope jsonb)` (يلتقط `book_qty_at_start` و`started_at`)، `stock_count_record(p_company_id, p_count_id, p_lines jsonb [{item_id, batch_id?, counted_qty}])` (تراكمي، آخر قيمة تفوز)، `stock_count_submit`، `stock_count_post` (`inventory.count.post`) — الفرق = `counted − (book_at_start + moves after started_at)`؛ حركة `count_adjust` وقيد `inventory_adjust`.

- [ ] **Step 1: اختبارات:** دفتري 50 عند البدء، بيع 5 أثناء الجرد، عدّ 44 ⇒ فرق −1 فقط؛ ترحيل بدون إذن ⇒ `INSUFFICIENT_PERMISSION`؛ صنف خارج النطاق ⇒ `VALIDATION_FAILED`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): stock counts`.

### Task 7: الإتلاف والهالك

**Files:** `…000007_inv_adjustments.sql`، `tests/inventory/adjustments.test.sql`

**Interfaces:**
- Produces: `stock_adjustments, stock_adjustment_lines`؛ `stock_adjustment_post(p_company_id, p_adjustment jsonb {warehouse_id, reason in ('expired','damaged','lost','other'), lines:[{item_id, batch_id?, unit_id, qty, note?}]})` — `inventory.adjust`؛ صادر بالتكلفة وقيد `inventory_loss` مدين / `inventory` دائن.

- [ ] **Step 1: اختبارات:** إتلاف 3 من تشغيلة منتهية ⇒ الرصيد والقيد صحيحان؛ صنف متتبع بلا تشغيلة ⇒ `BATCH_REQUIRED`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): write-offs`.

### Task 8: استيراد الأصناف وتقارير المخزون

**Files:** `…000008_inv_imports_reports.sql`، `tests/inventory/imports_reports.test.sql`

**Interfaces:**
- Produces: `import_items_validate`, `import_items_apply(p_company_id, p_rows jsonb)` — صف `{code, name_ar, category, base_unit, units:"كرتونة:24;شوال:50", barcodes:"…;…", price_currency, price_retail, price_wholesale, tax, min_stock, track_batches, is_weighed, scale_code}`؛ يُنشئ التصنيفات والوحدات الناقصة؛ يسجّل `import_jobs`.
- Produces تقارير (`p_filters jsonb`): `report_stock_balances`, `report_stock_valuation` (`inventory.cost.view`)، `report_item_card`, `report_low_stock`, `report_expiry(+days)`, `report_slow_moving(+days)`, `report_negative_stock`, `report_goods_in_transit`.

- [ ] **Step 1: اختبارات:** استيراد 500 صف في أقل من 5 ثوانٍ محلياً؛ صف بوحدة مكررة ⇒ خطأ الصف؛ قيمة التقييم = رصيد حساب `inventory` (ثابت TRD 06)؛ `report_expiry(30)` يعيد التشغيلات خلال 30 يوماً فقط.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(inventory): item import and inventory reports`.

### Task 9: واجهة المخزون

**Files:** `src/features/inventory/*`، صفحات `inventory/*`، Route Handlers، `e2e/inventory.spec.ts`

**Interfaces:**
- Consumes: كل RPCs أعلاه عبر `inventoryRepo` ← `inventoryService` ← Actions (`saveItemAction`, `generateBarcodeAction`, `bulkPriceAction`, `sendTransferAction`, `receiveTransferAction`, `startCountAction`, `recordCountAction`, `postCountAction`, `postAdjustmentAction`, `importItemsAction`) وRoute Handlers (`/api/inventory/lookup`, `/api/inventory/reports/[report]`).
- شاشات: قائمة الأصناف (بحث، تصفية، تمرير keyset)، محرر الصنف (الوحدات والباركود والأسعار في صفحة واحدة)، طباعة ملصقات (A4 وطابعة ملصقات)، الأرصدة، التحويل (إرسال/استلام)، الجرد من الموبايل بمسح الباركود، الإتلاف، الاستيراد (SheetJS ← معاينة الأخطاء ← تطبيق).

- [ ] **Step 1: Playwright:** إنشاء صنف بكرتونة 24 وباركودين ثم البحث بالباركود؛ صنف بالدولار يتغير سعره المعروض بعد تحديث سعر الصرف؛ تحويل من فرع لآخر بحسابين مختلفين (مرسل ثم مستلم)؛ جرد على عرض 390px؛ استيراد ملف فيه صف خاطئ ⇒ المعاينة تبرزه ولا يُطبّق شيء حتى يُصحّح؛ الكاشير لا يرى عمود التكلفة.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS + لقطات → **Step 5:** `graphify update .` وCommit `feat(inventory): inventory ui`.

---

## معيار قبول المرحلة

معايير PRD 03 §14 كلها اختبارات خضراء.
