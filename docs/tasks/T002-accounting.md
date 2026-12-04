# T002 — الحسابات والعملات: خطة التنفيذ

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** محرك محاسبي بالقيد المزدوج تتغذى منه كل الوحدات: دليل حسابات بقالب، ربط حسابات، فترات وإقفال، أسعار صرف يدوية، قيود يدوية وتلقائية متوازنة، سندات ومصروفات، ضرائب، أرصدة افتتاحية، والتقارير المحاسبية.

**Architecture:** كل ترحيل عبر `private.post_journal` داخل معاملة RPC المصدر؛ التوازن مفروض بـ trigger مؤجل؛ المبالغ بالجنيه في `debit/credit` والعملة الأصلية في `amount_currency`. الواجهة تتبع الطبقات الأربع.

**Tech Stack:** كما في T001، + `decimal.js` في `src/lib/money`.

**Spec:** `docs/prd/02-accounting.md`، `docs/trd/01` §9–10، `docs/trd/02` §1، `docs/trd/03` §4 و§10–11، `docs/database.md` §2.

## Global Constraints

- كل ما في T001 Global Constraints.
- المبالغ `numeric(20,4)`، أسعار الصرف `numeric(20,8)`؛ التقريب half-up لخانتين في `private.round_money` و`src/lib/money` بنفس حالات الاختبار.
- فرق التقريب في القيد ≤ 1 جنيه يذهب لحساب `rounding`، وأكبر منه ⇒ `UNBALANCED_ENTRY`.
- الحسابات النظامية (`system_key`): `cash, bank_default, ar, ap, inventory, cogs, sales, sales_returns, sales_discount, tax_output, tax_input, fx_gain, fx_loss, rounding, cash_over_short, inventory_loss, inventory_adjust, goods_in_transit, salaries_expense, salaries_payable, employee_advances, opening_balance, retained_earnings, current_year_earnings, interbranch` (25 مفتاحاً، شجرة المالك المعتمدة في `docs/accounting/chart-of-accounts.csv`؛ أرباح فروق العملة إلى `fx_gain` والخسائر إلى `fx_loss`) — لا تُحذف ولا تُعطّل.
- جاري الفروع (`1155`، المفتاح `interbranch`، قرار المالك 2026-11-30): حساب نظامي لا يقبل سطراً يدوياً (`system_only`) ولا رصيداً افتتاحياً؛ يضيف `private.post_journal` تلقائياً سطري موازنة على `1155` لكل زوج فروع حتى يصفر صافي كل فرع داخل كل قيد، ويحمل كل سطر الفرع المقابل في `journal_lines.counterparty_branch_id`. التقارير الموحدة تستبعده (تحذير `INTERBRANCH_NOT_ZERO` إن لم يصفر)، وتقارير الفرع تعرضه أصلاً مديناً أو التزاماً دائناً؛ المطابقة في `report_interbranch`.
- حسابات المراقبة (T003 Task CA، قرار المالك 2026-12-01): `accounts.is_control` على 1141 و1131 و2111 (و1133 للجملة) لا يقبل سطراً يدوياً ولا رصيداً افتتاحياً مباشراً (`control_account`)؛ يتغذى من المستندات والسندات بطرف فقط.
- سعر صرف أقدم من 24 ساعة ⇒ تحذير `RATE_STALE` لا خطأ.
- المستند المرحّل لا يُعدّل؛ الإلغاء بقيد عكسي مرتبط بـ `reversal_of`.

## Review Focus

1. **قيد متعدد السطور بعملتين** تقريب كل سطر بالجنيه يترك فرقاً ⇒ يذهب لـ `rounding` إذا ≤ 1 (Task 4).
2. **ترحيل بتاريخ قديم يقع في فترة مقفلة** ⇒ `PERIOD_CLOSED` (Task 2، Task 4).
3. **إقفال فترة أثناء ترحيل متزامن** ⇒ القفل على صف الفترة يمنع ترحيلاً يمر بعد الإقفال (Task 2).
4. **عكس قيد معكوس مسبقاً** ⇒ `DOCUMENT_NOT_DRAFT` (Task 4).
5. **إدخال سعر صرف بأرقام عربية أو فاصلة** (`٢٦٥٠`، `2,650`) ⇒ يُحوَّل إلى `2650` في الواجهة قبل الإرسال (Task 8).

---

## File Structure

```
supabase/migrations/
  20261215000001_acc_accounts_mappings.sql
  20261215000002_acc_fiscal_periods.sql
  20261215000003_acc_exchange_rates_money.sql
  20261215000004_acc_journals.sql
  20261215000005_acc_cash_vouchers.sql
  20261215000006_acc_taxes_opening.sql
  20261215000007_acc_reports.sql
supabase/tests/accounting/{accounts,periods,rates,journals,vouchers,taxes_opening,reports}.test.sql
src/lib/money/{index.ts, __tests__/money.test.ts, vectors.json}
src/features/accounting/{actions.ts,service.ts,repository.ts,schemas.ts,components/*}
src/app/(app)/[companyId]/accounting/{accounts,journals,vouchers,periods,reports}/page.tsx
src/app/api/accounting/reports/[report]/route.ts
e2e/accounting.spec.ts
```

---

### Task 1: دليل الحسابات والقالب والربط

**Files:** `…000001_acc_accounts_mappings.sql`، `tests/accounting/accounts.test.sql`

**Interfaces:**
- Produces: جدولا `accounts`, `account_mappings` (`database.md` §2)؛ جدول قوالب `private.coa_templates(activity_type, code, parent_code, name_ar, name_en, type, is_group, system_key)` بقالبَي `supermarket` و`wholesale` (يتشاركان الحسابات النظامية، ويختلف الجملة بحساب «عملاء الجملة» و«خصم كمية»).
- Produces RPC: `account_upsert(p_company_id uuid, p_account jsonb)`, `account_deactivate(p_company_id uuid, p_account_id uuid)`, `account_mapping_set(p_company_id uuid, p_key text, p_account_id uuid, p_branch_id uuid default null)` — إذن `accounting.accounts.manage`.
- Produces: `private.mapped_account(p_company uuid, p_branch uuid, p_key text) returns uuid` (الفرع أولاً ثم الشركة؛ غياب الربط ⇒ `VALIDATION_FAILED {field:'account_mapping', key}`).
- Modifies: `onboarding_create_company` (نفس التوقيع) ينسخ القالب حسب `activity_type` وينشئ الربط الافتراضي (صندوق الفرع يُنشأ في Task 5).

- [ ] **Step 1: اختبارات:** شركة جديدة فيها كل `system_key` الـ22 مرة واحدة؛ `account_deactivate` لحساب نظامي ⇒ `IN_USE`؛ حساب عليه قيود ⇒ `IN_USE`؛ حساب فرعي تحت حساب غير تجميعي ⇒ `VALIDATION_FAILED`؛ `mapped_account` لفرع له ربط خاص يعيده، ولغيره يعيد ربط الشركة؛ كاشير يستدعي `account_upsert` ⇒ `INSUFFICIENT_PERMISSION`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(accounting): chart of accounts, templates and mappings`.

### Task 2: السنوات والفترات المالية

**Files:** `…000002_acc_fiscal_periods.sql`، `tests/accounting/periods.test.sql`

**Interfaces:**
- Produces: `fiscal_years`, `fiscal_periods`؛ `private.assert_period_open(p_company uuid, p_date date)` (تقفل صف الفترة `for share`؛ مغلقة ⇒ `PERIOD_CLOSED`)؛ `private.first_open_date(p_company uuid, p_date date) returns date`.
- Produces RPC: `fiscal_period_close(p_company_id, p_period_id)` (`accounting.period.close`، تقفل الصف `for update`)، `fiscal_period_reopen(p_company_id, p_period_id, p_reason text)` (owner فقط، يُسجَّل السبب في التدقيق)، `fiscal_year_close(p_company_id, p_year_id)` (يتطلب كل الفترات مغلقة؛ قيد إقفال الإيرادات والمصروفات إلى `retained_earnings` وينشئ السنة التالية).
- Modifies: onboarding ينشئ السنة الحالية (يناير–ديسمبر) بفترات شهرية مفتوحة.

- [ ] **Step 1: اختبارات:** 12 فترة متصلة بلا فجوات؛ `assert_period_open` في فترة مغلقة ⇒ `PERIOD_CLOSED`؛ `first_open_date('2026-03-15')` وآذار مغلق ⇒ `2026-04-01`؛ إعادة فتح من محاسب ⇒ `INSUFFICIENT_PERMISSION`؛ إقفال سنة بفترة مفتوحة ⇒ `VALIDATION_FAILED`؛ معاملتان: الأولى تقفل الفترة والثانية ترحّل فيها ⇒ الثانية تنتظر ثم ترمي `PERIOD_CLOSED` (Review Focus 3، اختبار بـ `dblink` أو اختبار تكامل في Vitest).
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(accounting): fiscal years and periods`.

### Task 3: أسعار الصرف ومكتبة المال

**Files:** `…000003_acc_exchange_rates_money.sql`، `tests/accounting/rates.test.sql`، `src/lib/money/{index.ts,vectors.json,__tests__/money.test.ts}`

**Interfaces:**
- Produces: `exchange_rates`؛ `exchange_rate_set(p_company_id uuid, p_currency text, p_rate numeric)` (`rates.manage`، حد `private.hit` 60/ساعة، `p_rate > 0`)؛ `private.current_rate(p_company uuid, p_currency text, p_at timestamptz) returns numeric` (`p_at` إلزامي بلا قيمة افتراضية: المستند يقرأ لحظة واحدة ويمررها لكل السطور) (SDG ⇒ 1؛ لا سعر ⇒ `VALIDATION_FAILED {field:'exchange_rate'}`)؛ `private.rate_age_minutes(...)`.
- Produces: `private.round_money(p_value numeric, p_scale int default 2) returns numeric` (half-up)، `private.round_to_step(p_value numeric, p_step numeric) returns numeric` (لأقرب مضاعف، half-up؛ step 0 أو null ⇒ round_money).
- Produces TS: `roundMoney(v: Decimal | string, scale = 2): Decimal`، `roundToStep(v, step): Decimal`، `formatMoney(v, currency: 'SDG'|'USD', opts: {audience: 'merchant'|'accountant'}): string` (التاجر: بلا كسور صفرية بالجنيه)، `parseAmountInput(s: string): string | null` (يقبل الأرقام العربية `٠-٩` والفواصل).
- `vectors.json`: 20 حالة مشتركة `{in, scale|step, out}` يختبرها pgTAP وVitest معاً، منها `2.005→2.01`، `-2.005→-2.01`، `13249.5 step 50→13250`، `13224.99 step 50→13200`.

- [ ] **Step 1: اختبارات:** المتجهات الـ20 في الطرفين؛ `parseAmountInput('٢٬٦٥٠')` ⇒ `'2650'`، `'2,650.5'` ⇒ `'2650.5'`، `'abc'` ⇒ `null`؛ `exchange_rate_set` بسعر 0 ⇒ `VALIDATION_FAILED`؛ سعران في نفس اليوم ⇒ `current_rate` يعيد الأحدث؛ `current_rate` في وقت سابق للسعر الثاني يعيد الأول.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(accounting): exchange rates and money rounding`.

### Task 4: محرك القيود

**Files:** `…000004_acc_journals.sql`، `tests/accounting/journals.test.sql`

**Interfaces:**
- Produces: `journal_entries`, `journal_lines` (+ `unique(company_id, source_type, source_id) where status='posted'`، check سطر مدين أو دائن فقط)؛ constraint trigger مؤجل `private.check_entry_balanced()`.
- Produces: `private.post_journal(p_company uuid, p_branch uuid, p_date date, p_source_type text, p_source_id uuid, p_description text, p_lines jsonb) returns uuid` — كل سطر `{account_id | account_key, debit|credit (بعملة السطر), currency, exchange_rate, party_type?, party_id?, memo?}`؛ تحسب الجنيه بـ `round_money(amount * rate)`، تضيف سطر `rounding` إن لزم (≤1)، تستدعي `assert_period_open`، ترقيم `JV`، `audit_event('post')`.
- Produces: `private.reverse_journal(p_company uuid, p_entry uuid, p_date date, p_reason text) returns uuid`.
- Produces RPC: `journal_save_draft(p_company_id uuid, p_entry jsonb)`, `journal_post(p_company_id uuid, p_entry_id uuid)`, `journal_reverse(p_company_id uuid, p_entry_id uuid, p_reason text)` — `accounting.journal.post`؛ القيد اليدوي `source_type='manual'`.

- [ ] **Step 1: اختبارات:** قيد 100 مدين / 99 دائن ⇒ `UNBALANCED_ENTRY`؛ سطر USD 33.335 × 2650 + سطر SDG مقابل ⇒ متوازن مع سطر `rounding` ≤ 1 (Review Focus 1)؛ فرق 5 ⇒ `UNBALANCED_ENTRY`؛ ترحيل بتاريخ فترة مغلقة ⇒ `PERIOD_CLOSED`؛ مصدر مرحّل مرتين بنفس `source_id` ⇒ `DUPLICATE`؛ عكس ⇒ قيد معاكس والأصل `reversed`؛ عكس ثانٍ ⇒ `DOCUMENT_NOT_DRAFT` (Review Focus 4)؛ `update journal_lines` مباشرة ⇒ `42501`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(accounting): balanced journal engine`.

### Task 5: الصناديق والسندات والمصروفات وفروق العملة

**Files:** `…000005_acc_cash_vouchers.sql`، `tests/accounting/vouchers.test.sql`

**Interfaces:**
- Produces: `cash_accounts`, `vouchers`, `voucher_allocations`؛ onboarding ينشئ صندوق `SDG` للفرع الرئيسي، و`branch_upsert` ينشئ صندوقاً لكل فرع جديد (نفس التوقيعات).
- Produces RPC: `voucher_save_draft(p_company_id, p_voucher jsonb)`, `voucher_post(p_company_id, p_voucher_id)`, `voucher_cancel(p_company_id, p_voucher_id, p_reason)` — `cash.vouchers.post`؛ النوع `expense` بإذن `cash.expense.post` (المالك ومدير الفرع) ويقبل `{category_account_id, amount, cash_account_id, note, attachment_path?}`؛ النوع `transfer` بين صندوقين/بنكين.
- Produces: `private.allocate_settlement(p_company uuid, p_voucher uuid, p_allocations jsonb) returns numeric` — لكل تخصيص `{document_type, document_id, amount}` يحسب `fx_diff_base = round_money(amount × (rate_pay − rate_doc))` ويعيد المجموع لسطر `fx_gain`/`fx_loss` في القيد. يُستخدم في T004 (تحصيل) وT005 (سداد)؛ هنا يُختبر بمستند وهمي من مخطط `tests`.

- [ ] **Step 1: اختبارات:** مصروف كهرباء 50,000 من صندوق الفرع ⇒ قيد (مصروف مدين / صندوق دائن)؛ مدير فرع يصرف من صندوق فرع آخر ⇒ `BRANCH_OUT_OF_SCOPE`؛ تخصيص USD 100 بسعر مستند 2500 ودفع بسعر 2700 ⇒ `fx_diff_base = 20000` وسطر `fx_diff` دائن (خسارة للدائن/ربح للمدين حسب الطرف)؛ إلغاء سند ⇒ قيد عكسي؛ مرفق بمسار شركة أخرى ⇒ `VALIDATION_FAILED`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(accounting): cash accounts, vouchers, expenses and fx settlement`.

### Task 6: الضرائب والأرصدة الافتتاحية

**Files:** `…000006_acc_taxes_opening.sql`، `tests/accounting/taxes_opening.test.sql`

**Interfaces:**
- Produces: `taxes`؛ `tax_upsert(p_company_id, p_tax jsonb)` (`accounting.settings.manage`، يُضاف في T001 Task 2؛ `0 ≤ rate ≤ 100`)؛ `private.compute_tax(p_amount numeric, p_rate numeric, p_inclusive bool) returns table(net numeric, tax numeric)`.
- Produces: `opening_balances_validate(p_company_id, p_rows jsonb) returns jsonb` (أخطاء لكل صف `{row, field, code}`)، `opening_balances_apply(p_company_id, p_rows jsonb)` (`accounting.opening`؛ ≤1000 سطر للقيد الواحد (الصفوف + سطر 3214 لكل فرع)؛ قيد `source_type='opening'` بتاريخ أول يوم في السنة؛ الفرق إلى `opening_balance`). متابعة T002-B: القوائم الأطول تُستورد على دفعات `{import_id, batch_no, batch_count, rows}` (قيد لكل دفعة، بالترتيب، قابلة للتكرار بأمان)، و`opening_balances_undo(p_company_id, p_reason)` للمالك يعكس كل قيود السنة الافتتاحية؛ متابعة T002-C: لا استيراد جديد ما دام استيراد سنة سابقة غير مكتمل (`incomplete_previous_year`)، والتراجع يبدأ به؛ حد `import_*_apply`.

- [ ] **Step 1: اختبارات:** `compute_tax(1150, 15, true)` ⇒ `(1000, 150)`؛ `compute_tax(1000, 15, false)` ⇒ `(1000, 150)`؛ صفوف افتتاحية برمز حساب غير موجود ⇒ خطأ للصف فقط في validate ولا شيء يُكتب في apply؛ صفوف سليمة غير متوازنة ⇒ الفرق في `opening_balance` والقيد متوازن.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(accounting): taxes and opening balances`.

### Task 7: التقارير المحاسبية

**Files:** `…000007_acc_reports.sql`، `tests/accounting/reports.test.sql`

**Interfaces:**
- Produces (قراءة، `p_write=false`، `p_filters jsonb {from, to, branch_ids?, level?}`، تقاطع الفروع مع نطاق المستخدم): `report_trial_balance`, `report_general_ledger(+account_id)`, `report_income_statement`, `report_balance_sheet(+as_of)`, `report_cash_movement`, `report_tax`, `report_fx_differences` — إذن `reports.profit.view` لكل تقارير المحاسبة (ومعها `report_interbranch`، Task 7b)؛ تعيد `jsonb {rows, totals}`؛ `statement_timeout` محلي 15s.

- [ ] **Step 1: اختبارات (fixture بقيود معروفة):** مجموع مدين ميزان المراجعة = مجموع دائنه؛ صافي الدخل من قائمة الدخل = الفرق في الميزانية العمومية لحقوق الملكية؛ الميزانية متوازنة؛ مستخدم بنطاق فرع واحد يطلب فرعين ⇒ يرى فرعه فقط؛ كاشير ⇒ `INSUFFICIENT_PERMISSION`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS → **Step 5:** Commit `feat(accounting): accounting reports`.

### Task 8: واجهة الحسابات

**Files:** `src/features/accounting/*`، صفحات `accounting/{accounts,journals,vouchers,periods,reports}`، `src/app/api/accounting/reports/[report]/route.ts`، عنصر «سعر الدولار» في الشريط العلوي، شاشة «دفعت مصروف» للتاجر، `e2e/accounting.spec.ts`

**Interfaces:**
- Consumes: RPCs Tasks 1–7 عبر `accountingRepo` ← `accountingService` ← Actions (`setExchangeRateAction`, `postJournalAction`, `reverseJournalAction`, `postVoucherAction`, `postExpenseAction`, `closePeriodAction`) وRoute Handlers للتقارير.
- واجهة المحاسب: شجرة الحسابات، محرر القيد (سطور، مجموعان، زر ترحيل معطّل حتى التوازن)، التقارير بجداول `LedgerTable` وتصدير Excel/PDF.
- واجهة التاجر: «دفعت مصروف» (المبلغ، النوع، الصندوق) بلا مصطلحات محاسبية؛ «سعر الدولار اليوم» بحقل يقبل الأرقام العربية.

- [ ] **Step 1: Playwright:** المالك يحدّث سعر الدولار بإدخال `٢٬٦٥٠` ⇒ يظهر `2,650` (Review Focus 5)؛ المحاسب ينشئ قيداً غير متوازن ⇒ زر الترحيل معطّل والفرق ظاهر؛ يرحّله متوازناً ⇒ يظهر في ميزان المراجعة؛ التاجر «دفعت مصروف» ⇒ يظهر في «آخر العمليات» بنص «دفعت مصروف كهرباء» لا «سند صرف»؛ سعر أقدم من 24 ساعة ⇒ Banner تحذير.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS + لقطات → **Step 5:** `graphify update .` وCommit `feat(accounting): accountant and merchant accounting ui`.

---

## معيار قبول المرحلة

معايير PRD 02 §10 كلها اختبارات خضراء، بما فيها قيد فرق العملة لفاتورة 2,500 تُسدد بـ 2,700.
