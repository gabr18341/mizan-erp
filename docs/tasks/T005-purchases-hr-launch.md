# T005 — المشتريات والرواتب والإطلاق: خطة التنفيذ

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** المشتريات من أمر الشراء حتى السداد، الموارد البشرية والرواتب بالسلف والحضور، باقي التقارير، ثم اختبار الأداء والأمان وتجهيز بيئة الإنتاج للإطلاق.

**Architecture:** نفس أنماط T002–T004: RPC ذرية، `apply_stock_move` للاستلام، `post_journal` للقيود، `allocate_settlement` للسداد. الرواتب تُحسب في RPC وتُعتمد بقيد موزّع على الفروع.

**Tech Stack:** كما في T001.

**Spec:** `docs/prd/05-purchases.md`، `docs/prd/06-hr-payroll.md`، `docs/prd/07-reports.md`، `docs/trd/03` §8–9، `docs/trd/06` §6، `docs/trd/07` §1.6 و§3.2، `docs/trd/08` §5، `docs/database.md` §5–6.

## Global Constraints

- كل ما في T001–T004 Global Constraints.
- **ما أنجزته T004 مسبقاً ويُبنى عليه (لا يُعاد):** (1) سجل التسوية `private.settlement_sources` (سجّلت فيه T004 صفّي `sales_invoice` و`customer_debit`)؛ سداد الموردين **يضيف صفوفه** (عرض `private.settlement_*` لفاتورة المورد بنوع طرف `supplier`) ويستعمل `private.allocate_settlement` نفسه بدل محرك تسوية ثانٍ. (2) الرابط العام `/share/[token]` و`share_link_create` و`share_link_revoke` و`public_document_view` و`private.share_links` (T004، migration 20270112000005)؛ **قيد `document_type` فيه ثلاثة أنواع فقط** (`sales_invoice`, `sales_return`, `customer_receipt`) فقسيمة الراتب (`payslip`) تتطلب توسيع القيد وتوسيع `private.share_doc_visible`. (3) منطقة الدوال `dub1` مضبوطة في `vercel.json`.
- فاتورة الشراء = الاستلام (مستند واحد)؛ الأصناف المتتبعة تتطلب `batch_no` و`expiry_date` ⇒ وإلا `BATCH_REQUIRED`.
- المصاريف الإضافية تُوزّع على السطور **بنسبة القيمة بالجنيه** وتدخل تكلفة الوحدة.
- سعر صرف فاتورة الشراء افتراضياً `current_rate`، وتعديله بإذن `purchases.rate.override` (المحاسب والمالك).
- الرواتب: يوم الغياب = الراتب الأساسي ÷ `hr_settings.absence_divisor` (افتراضياً 30)؛ القواعد القانونية (التأمينات، الضريبة) **إعدادات** في `pay_components`، لا منطق ثابت.
- كل جداول الرواتب والراتب الأساسي تحت `hr.payroll.view`؛ مدير الفرع يسجّل الحضور فقط.
- الإطلاق: لا `supabase db push` ولا نشر Vercel ولا تغيير إعدادات Auth/Firewall في الإنتاج إلا بموافقة المالك على كل خطوة.
- **ثابت الكسور (R54، من T003):** فاتورة الشراء/الاستلام ومرتجع الشراء يستدعيان `private.qty_fraction_check(company, item, unit, qty, factor)` لكل سطر (الكمية المُدخلة وكميتها بالوحدة الأساسية)، فلا يصير رصيد صنف كسرياً في وحدة أساسية لا تقبل الكسور؛ وفاتورة الشراء المسودة مستند مفتوح يمنع تغيير الوحدة الأساسية أو `track_batches` أو `is_weighed` في `item_upsert` (أضفها إلى `open_documents`). قيود تكلفة الاستلام على حسابات حساسة للتكلفة (`inventory`، `goods_in_transit`).
- قائمة الإطلاق (T003 Task 8 m-13): حجم `audit.log` (صف تدقيق لكل صف كتالوج مكتوب، ≈ 24 ألفاً لاستيراد بالحدّين الأقصيين) وسياسة الاحتفاظ والأرشفة.
- قائمة الإطلاق (T005 Task 13، حكم المراقب): **قبل** تطبيق أي migration على الإنتاج تمسّ الفهارس أو دوال التقارير (منها `20270120000014_perf_t005_indexes`): شغّل سير العمل `perf` يدوياً (GitHub Actions ← `perf` ← Run workflow، على الفرع المراد دمجه؛ لا يعمل تلقائياً على أي push أو PR) واقرأ نتيجته: كل الفحوص `ok`، ولا `FAIL` بزمن أو بقراءة جدول كبير كاملاً أو بقراءة صفوف شركة أخرى. الإخفاق يوقف التطبيق.
- قائمة الإطلاق (T005 Task 13، حكم المراقب): مستشارا Supabase (الأمان والأداء) **لم يُشغَّلا محلياً** (رفض نظام الصلاحيات تنزيل SQL الفحص من طرف ثالث). يشغّلهما المراقب على الإنتاج **مباشرة بعد** تطبيق الإصدار كفحص لاحق؛ أي خطأ (ERROR) يُعالج قبل الدمج.

## Review Focus

1. **موظف عُيّن أو انتهت خدمته في منتصف الشهر** ⇒ الراتب يُحسب بالتناسب: `basic × أيام الخدمة في الشهر ÷ absence_divisor` (قرار معتمد من المالك 2026-11-25) (Task 5).
2. **قسط سلفة أكبر من صافي الراتب** ⇒ يُخصم حتى صافي = 0 والباقي يُؤجَّل تلقائياً لقسط إضافي (Task 5).
3. **اعتماد مسير الرواتب مرتين** ⇒ `DOCUMENT_NOT_DRAFT` وقيد واحد (Task 5).
4. **فاتورة شراء بالدولار ومصاريف نقل بالجنيه** ⇒ المصاريف لا تُضرب في سعر الصرف (Task 2).
5. **مرتجع شراء لتشغيلة بِيع منها جزء** ⇒ الحد الأقصى = رصيد التشغيلة الحالي ⇒ `INSUFFICIENT_BATCH_QTY` (Task 3).

---

## File Structure

```
supabase/migrations/
  20270209000001_pur_suppliers_orders.sql
  20270209000002_pur_invoices.sql
  20270209000003_pur_returns_payments_reports.sql
  20270209000004_hr_core.sql
  20270209000005_hr_payroll.sql
  20270209000006_hr_reports.sql
supabase/tests/purchases/*.test.sql, supabase/tests/hr/*.test.sql
supabase/perf/{seed_large.sql, explain_checks.sql}
src/features/purchases/*, src/features/hr/*
src/app/(app)/[companyId]/{purchases,hr}/*
docs/runbooks/{production-deploy.md, rollback.md}
e2e/purchases.spec.ts, e2e/hr.spec.ts
```

---

### Task 1: الموردون وأوامر الشراء

**Files:** `…000001_pur_suppliers_orders.sql`، `tests/purchases/suppliers_orders.test.sql`

**Interfaces:**
- Produces: `suppliers, purchase_orders, purchase_order_lines`؛ `supplier_upsert` (`purchases.suppliers.manage`)، `purchase_order_save`، `purchase_order_from_shortages(p_company_id, p_warehouse_id) returns jsonb` (مسودات أوامر مجمّعة حسب آخر مورد لكل صنف تحت الحد الأدنى؛ الكمية = `min_stock × 2 − الرصيد`)؛ `supplier_statement`.

- [ ] **Step 1: اختبارات:** 3 أصناف ناقصة من موردين ⇒ مسودتا أمر؛ صنف بلا مورد سابق ⇒ يُعاد في `unassigned`؛ أمر الشراء لا يحرّك مخزوناً ولا قيوداً.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(purchases): suppliers and purchase orders`.

### Task 2: فواتير المشتريات

**Files:** `…000002_pur_invoices.sql`، `tests/purchases/invoices.test.sql`

**Interfaces:**
- Produces: `purchase_invoices, purchase_invoice_lines, purchase_invoice_extra_costs`؛ `purchase_invoice_save_draft`، `purchase_invoice_post(p_company_id, p_invoice_id) returns jsonb` (`purchases.invoice.post`)، `purchase_invoice_cancel`.
- الترحيل: `lock_items` ← لكل سطر: إنشاء/إيجاد `batches` ← تكلفة الوحدة بالجنيه = `round_money((unit_cost × (1 − discount) × rate) + allocated_extra_cost_base / base_qty, 6)` ← `apply_stock_move` وارد؛ قيد: المخزون + ضريبة المشتريات مدين، المورد/الصندوق/البنك دائن؛ الدفعات كما في المبيعات.
- إذن جديد `purchases.rate.override` يُضاف إلى `role_permissions` في هذه الـ migration (للأدوار `owner` و`accountant`)، ويُضاف لقطة `rpc-signatures.json` للدوال الجديدة.
- الرد يتضمن `price_suggestions: [{item_id, unit_id, old_cost, new_cost, current_price, margin_pct}]` للأصناف التي تغيّرت تكلفتها (للعرض فقط).

- [ ] **Step 1: اختبارات:** فاتورة USD 100 (10 × 10) بسعر 2600 ومصاريف نقل 26,000 SDG ⇒ تكلفة الوحدة `(10 × 2600) + 2,600 = 28,600` (Review Focus 4)؛ مصاريف على سطرين بقيم 1:3 ⇒ توزيع 25%/75%؛ صنف متتبع بلا تشغيلة ⇒ `BATCH_REQUIRED`؛ متوسط التكلفة بعد الاستلام صحيح؛ تعديل السعر بلا إذن ⇒ `INSUFFICIENT_PERMISSION`؛ إلغاء ⇒ عكس الحركات والقيد.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(purchases): purchase invoices with landed cost`.

### Task 3: المرتجعات والسداد وتقارير المشتريات

**Files:** `…000003_pur_returns_payments_reports.sql`، `tests/purchases/returns_payments.test.sql`

**Interfaces:**
- Produces: `purchase_returns(+lines)`، `purchase_return_post` (`purchases.return.post`؛ `batch_id` إلزامي للمتتبعة؛ الكمية ≤ رصيد التشغيلة في المخزن ⇒ وإلا `INSUFFICIENT_BATCH_QTY` (Review Focus 5)؛ بتكلفة المتوسط الحالية)؛ `supplier_payment_post` (يستخدم `allocate_settlement`)؛ `import_suppliers_validate/apply`؛ تقارير `report_ap_aging`, `report_purchases_summary`.

- [ ] **Step 1: اختبارات:** سداد فاتورة USD بسعر أعلى ⇒ قيد فرق عملة؛ أعمار الموردين = كشوفهم؛ مرتجع يتجاوز رصيد التشغيلة ⇒ الخطأ.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(purchases): returns, supplier payments and reports`.

### Task 4: الموارد البشرية الأساسية

**Files:** `…000004_hr_core.sql`، `tests/hr/core.test.sql`

**Interfaces:**
- Produces: `departments, employees, employee_salary, pay_components, employee_components, attendance_days, leave_types, leave_balances, employee_advances, advance_installments, hr_settings` (`database.md` §6).
- Produces RPC: `employee_upsert`, `employee_salary_set`, `employee_component_set` (`hr.employees.manage`)؛ `attendance_record(p_company_id, p_rows jsonb)` و`attendance_import(...)` (`hr.attendance.manage`، نطاق الفرع، صف لكل موظف/يوم، upsert)؛ `advance_create(p_company_id, p_advance jsonb {employee_id, amount, installment_amount | installments, start_month, cash_account_id})` (قيد `employee_advances` مدين / صندوق دائن، وجدول أقساط)، `advance_installment_postpone`.
- Modifies: onboarding ينشئ `hr_settings` وقالب `pay_components` (بدل سكن، بدل مواصلات، تأمينات اجتماعية موظف، تأمينات اجتماعية صاحب عمل، ضريبة دخل) بنسب **0** حتى يراجعها المحاسب القانوني.

- [ ] **Step 1: اختبارات:** مدير فرع يسجّل حضور فرعه ⇒ ينجح، ويقرأ `employee_salary` ⇒ 0 صفوف؛ سلفة 300,000 على 3 أقساط ⇒ 3 أقساط × 100,000؛ حضور مكرر لنفس اليوم ⇒ تحديث لا تكرار.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(hr): employees, components, attendance and advances`.

### Task 5: مسير الرواتب

**Files:** `…000005_hr_payroll.sql`، `tests/hr/payroll.test.sql`

**Interfaces:**
- Produces: `payroll_runs, payroll_lines, payroll_adjustments`.
- Produces RPC:
  - `payroll_run_create(p_company_id, p_month date, p_branch_id uuid default null) returns jsonb` (`hr.payroll.prepare`) — لكل موظف نشط في الشهر: الأساسي بالتناسب (Review Focus 1)، البدلات، الخصومات (ثابت أو نسبة من الأساسي)، الغياب `basic ÷ divisor × أيام الغياب بدون إذن`، التأخير حسب `late_rule`، الإضافي `ساعات × overtime_rate × (basic ÷ divisor ÷ 8)`، أقساط السلف المستحقة مقيدة بالصافي (Review Focus 2)؛ راتب بالدولار يُحوّل بسعر يوم الإنشاء (`payroll_runs.exchange_rate`).
  - `payroll_line_adjust(p_company_id, p_line_id, p_amount, p_reason)`.
  - `payroll_run_approve(p_company_id, p_run_id)` (`hr.payroll.post`) — `for update`؛ غير مسودة ⇒ `DOCUMENT_NOT_DRAFT` (Review Focus 3)؛ قيد الاستحقاق موزّع على فروع الموظفين؛ الأقساط `deducted`.
  - `payroll_run_pay(p_company_id, p_run_id, p_cash_account_id, p_employee_ids uuid[] default null)` — سند صرف يسدد `salaries_payable`.
  - `payroll_run_cancel` (مسودة فقط).

- [ ] **Step 1: اختبارات (PRD 06 §9):** 50 موظفاً في 3 فروع ⇒ يُحسب في < 5 ثوانٍ وقيده متوازن وموزّع على الفروع؛ السلفة 300,000 تصبح 0 بعد 3 أشهر؛ قسط 100,000 وصافي 60,000 ⇒ يُخصم 60,000 ويُضاف قسط 40,000 للشهر التالي؛ موظف عُيّن يوم 16 من شهر 30 يوماً براتب 300,000 ⇒ أساسي 150,000؛ اعتماد ثانٍ ⇒ الخطأ؛ مدير الفرع لا يقرأ `payroll_lines`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(hr): payroll runs`.

### Task 6: التقارير المتبقية وواجهات المشتريات والرواتب

**Files:** `…000006_hr_reports.sql`، `src/features/{purchases,hr}/*`، صفحات `purchases/*` و`hr/*`، قسيمة الراتب (`PrintableDocument` + رابط عام `document_type='payslip'`)، `e2e/{purchases,hr}.spec.ts`

**Interfaces:**
- Produces تقارير: `report_payroll_summary`, `report_advances`, `report_attendance`, `report_leave_balances`.
- Produces UI: «اشتريت بضاعة» المبسطة للتاجر وفاتورة الشراء الكاملة للمحاسب، اقتراح تحديث أسعار البيع بعد الترحيل، «علينا للموردين»، تحويل تنبيهات النقص إلى أمر شراء بضغطة؛ الموظفون، الحضور اليومي من الموبايل لمدير الفرع، السلف، المسير (حساب ← مراجعة وتعديل ← اعتماد ← صرف)، قسيمة الراتب عبر واتساب.

- [ ] **Step 1: Playwright:** شراء بالدولار مع مصاريف ثم ظهور اقتراح السعر؛ مدير فرع يسجّل الحضور ولا يرى شاشة الرواتب؛ مسير كامل حتى الصرف وإرسال قسيمة؛ لقطات 390px و1280px.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** `graphify update .` وCommit `feat(purchases,hr): ui and remaining reports`.

### Task 7: الأداء والأمان

**Files:** `supabase/perf/seed_large.sql`، `supabase/perf/explain_checks.sql`، `scripts/perf-check.ts`

**Interfaces:**
- Produces: بيانات شركة كبيرة (TRD 07 §3.2): 100,000 فاتورة، 10,000 صنف، 1,000,000 حركة مخزون، 3 فروع، 50 موظفاً.
- Produces: `explain_checks.sql` يشغّل `EXPLAIN (ANALYZE, BUFFERS)` لأهم 20 استعلاماً وتقريراً (اللوحة، ميزان المراجعة، الأستاذ، كشف عميل، الأعمار، الأرصدة، التقييم، كارت الصنف، `item_lookup`، `pos_bootstrap`، `pos_delta`، `pos_sync` بدفعة 50، …)؛ `perf-check.ts` يفشل إذا ظهر `Seq Scan` على `journal_lines`, `stock_moves`, `sales_invoices`, `sales_invoice_lines`, `audit.log` أو تجاوز تقرير 3 ثوانٍ.

- [ ] **Step 1:** شغّل `perf-check` ⇒ سجّل الإخفاقات.
- [ ] **Step 2:** أضف الفهارس الناقصة في migration جديدة مع سبب كل فهرس (TRD 07 §3.1 بند 10).
- [ ] **Step 3:** `perf-check` ⇒ PASS؛ `000_invariants` ⇒ PASS؛ مستشارا الأمان والأداء في Supabase **محلياً** ⇒ صفر أخطاء.
- [ ] **Step 4:** Commit `perf: large dataset checks and indexes`.

### Task 8: تجهيز الإنتاج (كل خطوة بموافقة المالك)

> **حلّ محلّه (T005 Task 14):** `docs/ops/production-deploy.md` (قائمة الإصدار) و`docs/ops/apply-t005-migrations.md` (التطبيق المرحلي، لا `supabase db push`) و`docs/ops/rollback.md` و`docs/ops/backup-restore.md`. المتابعات المؤجّلة في `docs/tasks/T005-followups.md`.

**Files:** `docs/runbooks/production-deploy.md`، `docs/runbooks/rollback.md`، `vercel.ts`

**Interfaces:**
- Produces: ~~منطقة الدوال `dub1`~~ **أُنجزت في T004 (`vercel.json`، `regions: ["dub1"]`)** (TRD 08 §5)، ويبقى: قواعد Vercel Firewall (TRD 07 §1.6): `/login`, `/signup` 10/دقيقة، `/share/*` 30/دقيقة، `/api/*` وServer Actions 300/دقيقة لكل IP.
- Produces runbook: قائمة migrations المعلّقة ← موافقة ← `supabase db push` ← مستشارو Supabase ← نشر Vercel ← اختبار دخان (دخول، فاتورة تجريبية في شركة اختبار، مزامنة جهاز تجريبي) ← مراقبة السجلات ساعة.
- إعدادات Supabase الإنتاج: حدود Auth، CAPTCHA للتسجيل، Max rows 1000، `statement_timeout` للأدوار، تفعيل PITR قبل أول عميل.

- [ ] **Step 1:** اكتب الـ runbooks وراجعها مع المالك.
- [ ] **Step 2 (بموافقة):** طبّق إعدادات Supabase الإنتاج واحدة واحدة.
- [ ] **Step 3 (بموافقة):** `supabase db push` بعد عرض القائمة.
- [ ] **Step 4 (بموافقة):** ربط Vercel ونشر `main` وتطبيق قواعد Firewall.
- [ ] **Step 5:** اختبار الدخان على الإنتاج ⇒ PASS؛ `graphify update .`؛ Commit `chore(release): production runbooks and config`.

---

## معيار قبول المرحلة

معايير PRD 05 §8 وPRD 06 §9 وPRD 07 §10 اختبارات خضراء، واختبار الأداء يمر على بيانات بحجم سنة، والإنتاج يعمل باختبار دخان ناجح.
