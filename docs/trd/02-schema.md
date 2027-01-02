# TRD 02 — مخطط الجداول

> كل جدول يتضمن الأعمدة المشتركة (TRD 01 §1) ما لم يُذكر غير ذلك. المفتاح `id uuid`. RLS حسب TRD 01 §5. الحقل `→` يعني مفتاحاً أجنبياً.
> **[قرار تقني]** = للمراجعة.

## 1. الحسابات (PRD 02)

```text
accounts            company_id, parent_id→accounts, code, name_ar, name_en,
                    type ('asset','liability','equity','revenue','expense'),
                    is_group bool, currency ('SDG','USD'), normal_balance ('debit','credit'), system_key text null  -- مفتاح نظامي مثل 'cash','ar','inventory'
                    is_cost_sensitive bool not null default false  -- [R20/T003-CC] لاصق: يُرفع عند ربط مفتاح تكلفة (inventory, cogs, goods_in_transit, inventory_loss, inventory_adjust) بالحساب ولا يُخفض؛ يُنسخ من قالب الدليل (العمود نفسه في private.coa_templates وفي chart-of-accounts.csv) ولا يُعدَّل من account_upsert. أي قيد فيه سطر على حساب كهذا «مقيّد»: لا يقرؤه من لا يملك inventory.cost.view
                    is_control bool not null default false  -- حساب مراقبة (1141/1131/2111، و1133 للجملة): بلا قيد يدوي ولا رصيد افتتاحي مباشر؛ يُنسخ من قالب الدليل ولا يُعدَّل من الواجهة
                    is_active · unique(company_id, code) · unique(company_id, system_key) where system_key not null

account_mappings    company_id, branch_id null, key text, account_id→accounts
                    -- key: cash, bank_default, ar, ap, inventory, cogs, sales, sales_returns,
                    --      sales_discount, tax_output, tax_input, fx_gain, fx_loss, rounding, cash_over_short,
                    --      inventory_loss, inventory_adjust, goods_in_transit, salaries_expense,
                    --      salaries_payable, employee_advances, opening_balance, retained_earnings,
                    --      current_year_earnings, interbranch   (25 مفتاحاً)
                    unique(company_id, branch_id, key)  -- الفرع يتقدّم على الشركة

exchange_rates      company_id, currency, rate numeric(20,8), effective_at timestamptz, entered_by
                    index(company_id, currency, effective_at desc)

journal_entries     company_id, branch_id, entry_date date, number, status ('draft','posted','reversed'),
                    client_request_id null (T002-D: مفتاح idempotency للقيد اليدوي؛ فريد مع company_id حين لا يكون null)
                    source_type text, source_id uuid, description, reversal_of→journal_entries,
                    posted_at, posted_by
                    unique(company_id, source_type, source_id) where status='posted'  -- قيد واحد لكل مستند

journal_lines       company_id, entry_id→journal_entries, line_no, account_id, branch_id,
                    debit numeric(20,4), credit numeric(20,4),          -- بالجنيه
                    currency, amount_currency numeric(20,4), exchange_rate,
                    party_type ('customer','supplier','employee') null, party_id uuid null, memo,
                    counterparty_branch_id→branches null  -- على 1155 (interbranch) فقط: الفرع المقابل
                    check (debit >= 0 and credit >= 0 and (debit = 0) <> (credit = 0))
                    index(company_id, account_id, entry_date*) · index(party_type, party_id)
                    -- *entry_date منسوخ في السطر للأداء [قرار تقني]
```
- trigger مؤجل (`deferrable initially deferred`) على `journal_lines` يتحقق من توازن كل قيد عند نهاية المعاملة.

```text
cash_accounts       company_id, branch_id, account_id→accounts, kind ('cash','bank'), name, currency
vouchers            company_id, branch_id, type ('receipt','payment','transfer','expense'),
                    number, voucher_date, status, cash_account_id, counter_account_id null,
                    party_type, party_id, currency, exchange_rate, amount, amount_base,
                    reference (رقم عملية بنكك), notes, attachment_path,
                    client_request_id null (مفتاح idempotency من العميل؛ فريد مع company_id حين لا يكون null),
                    request_hash text null (md5 من 32 خانة؛ T004 migration 20270112000004، لإعادة تنفيذ سند قبض العميل)
                    -- مستندات المخزون (T003) تحمل النمط نفسه: client_request_id + request_hash للإنشاء، ومفاتيح لكل خطوة
                    -- (receive_request_id، post_request_id، reverse_request_id، stock_count_record_requests، import_jobs.client_request_id)
voucher_allocations voucher_id, document_type, document_id, amount, amount_base, fx_diff_base
                    -- document_type 'customer_debit' (T004، migration 20270113000014): دين غير فاتورة سمّاه سند القبض؛ document_id = معرّف سطر القيد (journal_lines.id)
                    -- المدين، ويُدار عبر السجل private.settlement_sources والعرض private.settlement_customer_debits (انظر أدناه)
taxes               company_id, name_ar, rate numeric(7,4), is_inclusive, account_out, account_in, is_active,
                    kind ('standard' افتراضي | 'zero' خاضعة بنسبة صفر | 'exempt' معفاة؛ الصفرية والمعفاة نسبتها 0، T006 M1),
                    kind_corrected_at timestamptz null, kind_corrected_by uuid null→company_members (company_id, id)
                    (تصحيح نوع ضريبة صفرية قديمة مرة واحدة بـ tax_kind_correct؛ يُضبطان معاً، قيد taxes_kind_corrected_check، T007 T7-A2،
                    migration 20270122000003)
-- T007 T7-A1 (migration 20270122000001): seller_snapshot jsonb null على sales_invoices وsales_returns وsales_quotes وpurchase_orders
-- وvouchers وpayroll_runs: البائع (صف companies) كما كان يوم إصدار المستند؛ يكتبه مشغّل party_snapshot_seller وحده (انظر 03-rpc-catalog).
-- لا لقطة للشركة على purchase_invoices وpurchase_returns وأوراق المخزون والقيود: إعادة طباعتها تحمل هوية الشركة اليوم (قرار المالك، 2026-12-23).
opening_import_batches company_id, fiscal_year_id, import_id, batch_no, batch_count, row_count, rows_md5,
                    entry_id→journal_entries, result jsonb (نتيجة الدفعة تُعاد عند التكرار), created_by, created_at,
                    undone_at null, undone_by null
                    pk(company_id, import_id, batch_no) · unique(company_id, entry_id)
                    -- حالة استيراد الأرصدة الافتتاحية على دفعات؛ تكتبها دوال opening_balances_* فقط (لا إذن كتابة)،
                    -- وقراءة لمن له accounting.opening؛ التراجع يعلّم undone_at ولا يحذف
```

## 2. الأصناف والمخازن (PRD 03)

```text
item_categories     company_id, parent_id→item_categories, name_ar, name_en, is_active
                    unique nulls not distinct (company_id, parent_id, name_ar)
units               company_id, name_ar, name_en, is_active, allows_fractions (default false; كيلو/جرام/لتر true — O22، migration 12)   -- حبة، كرتونة، كيلو... (الاسم فريد بلا اعتبار للحالة بعد القص)
                    unique(company_id, name_ar)
items               company_id, code, name_ar, name_en, category_id, kind ('stock','service'),
                    base_unit_id→units, price_currency ('SDG','USD'), tax_id null→taxes,
                    track_batches bool, is_weighed bool, scale_code text null (أرقام قانونية بلا أصفار بادئة),
                    expiry_alert_days int default 30, min_stock numeric null, image_path, is_active
                    unique index (company_id, lower(code)) · unique(company_id, scale_code) where scale_code not null
                    check(is_weighed = (scale_code is not null)) · check(kind = 'stock' or not track_batches)
                    -- T003 Task 1: image_path لم يُنشأ بعد (لا RPC تضبطه)؛ فهرس GIN pg_trgm على name_ar
item_units          company_id, item_id, unit_id, factor numeric(20,6)   -- عدد الوحدات الأساسية
                    unique(company_id, item_id, unit_id) · unique(company_id, item_id, id) · check(factor > 0)
item_barcodes       company_id, item_id, item_unit_id, barcode text
                    unique(company_id, barcode) · FK (company_id, item_id, item_unit_id)→item_units (الوحدة تتبع الصنف)
price_lists         company_id, name_ar, name_en, is_default bool, is_active bool
                    unique(company_id, name_ar) · قائمة افتراضية واحدة لكل شركة (فهرس فريد جزئي)
item_prices         company_id, price_list_id, item_id, item_unit_id, price numeric(20,4)
                    -- price بعملة الصنف (items.price_currency)
                    unique(company_id, price_list_id, item_unit_id) · FK (company_id, item_id, item_unit_id)→item_units
branch_item_prices  company_id, branch_id, price_list_id, item_unit_id, price     -- سعر خاص للفرع
                    unique(company_id, branch_id, price_list_id, item_unit_id)
                    -- كل مفاتيح هذه الجداول مركّبة مع company_id (لا إشارة لصف شركة أخرى)
item_costs          company_id, item_id primary, avg_cost_base numeric(30,10), last_cost_base numeric(30,10) null,
                    stock_value_base numeric(20,2) default 0,   -- قيمة الصنف الدقيقة في الدفاتر (R17)، قد تكون سالبة
                    updated_at          -- محمي: RLS بإذن inventory.cost.view؛ يُنشأ صفه عند أول حركة للصنف
item_warehouse_settings  company_id, item_id, warehouse_id, min_stock numeric(20,6)   -- pk (company_id, item_id, warehouse_id)
batches             company_id, item_id, batch_no, expiry_date date null, production_date date null
                    unique(company_id, item_id, batch_no) · check(production_date <= expiry_date)
stock_balances      company_id, warehouse_id, item_id, batch_id null, qty numeric(20,6)
                    unique nulls not distinct (warehouse_id, item_id, batch_id)
stock_moves         company_id, branch_id, warehouse_id, item_id, batch_id null,
                    move_date timestamptz, qty numeric(20,6),   -- + وارد، − صادر، بالوحدة الأساسية، ≠ 0
                    move_type ('purchase_receipt','purchase_return','sale','sale_return','transfer_out','transfer_in',
                               'count_adjust','opening','opening_reversal','write_off','write_off_reversal','manual_issue','manual_receipt'), source_type, source_id, source_line_id
                    index(company_id, item_id, move_date) · index(company_id, source_type, source_id)
                    -- لا عمود تكلفة هنا (انظر stock_move_costs)؛ لا تعديل ولا حذف (trigger حارس STOCK_MOVE_IMMUTABLE)
stock_move_costs    move_id primary → stock_moves, company_id, unit_cost_base numeric(30,10),
                    cost_amount numeric(20,2) default 0,   -- ما يرحّله المستند إلى inventory لهذه الحركة: + مدين، − دائن
                    avg_cost_before, last_cost_before numeric(30,10) null,   -- متوسط الصنف وآخر تكلفته قبل الحركة (R29): يستعيدهما opening_reversal؛ تُسقطهما audit_strip
                    cost_diff_amount numeric(20,2) default 0, journal_entry_id null → journal_entries,
                    rounding_amount numeric(20,2) default 0   -- Task EN (O11): ما رحّله المحرك إلى rounding (5515) لصادر يصفّر الكمية أو يعبر الصفر: + مدين rounding / دائن inventory؛ تُسقطها audit_strip
                    neg_qty, covered_qty numeric(20,6) null ≥ 0,   -- N-4 (T004 Task 10): للخارجة ما نزل منها تحت صفر الكمية الإجمالية، وللداخلة ما سدّته من عجز: least(qty, greatest(-Q, 0)) (العابر 0)؛ null لحركات ما قبل 20270113000022
                    reverses_move_id null → stock_moves,   -- N-4: الداخلة تعكس أحدث خارجة غير معكوسة من المصدر نفسه (الصنف، الدفعة، source_type/id/line_id، خارج العابر)؛ فهرس stock_move_costs_reverses_idx
                    -- T003 Task 3: تكلفة الحركة في جدول منفصل لأن RLS لا يخفي عموداً: السياسة تشترط inventory.cost.view
                    -- ورؤية الحركة (نطاق الفرع). (cost_diff_amount ≠ 0 أو rounding_amount ≠ 0) ⇔ journal_entry_id ≠ null (قيد فرق التكلفة أو قيد التقريب `stock_rounding`)، ولا يجتمع الاثنان في حركة
v_stock_moves_costed  view (security_invoker): stock_moves + stock_move_costs، بشرط inventory.cost.view
stock_openings      id, company_id, status ('posted'|'undone'), entry_date, row_count (1..1000), rows_hash, branch_ids uuid[], journal_entry_id → journal_entries,
                    client_request_id, created_at, created_by, undone_at, undone_by, undone_reason, undo_entry_id → journal_entries
                    -- رأس مستند المخزون الافتتاحي (T003 Task 4): بلا أي عمود تكلفة؛ rows_hash بصمة الصفوف بتكلفتها (اسمها *_hash فيُسقطها audit_strip)
                    -- قراءة لمن يملك inventory.opening و inventory.cost.view معاً ويصل إلى كل فروع branch_ids؛ لا كتابة؛ فريد (company_id, client_request_id) حين لا يكون null
stock_transfers     company_id, number (فريد)، status ('draft','sent','received','cancelled'), source_warehouse_id, dest_warehouse_id,
                    source_branch_id, dest_branch_id, note, auto_receive, client_request_id/request_hash (T002-D), receive_request_id/receive_hash,
                    shortage_approved_by → company_members, doc_date (تاريخ الإرسال التجاري)، receive_date (تاريخ الاستلام التجاري)، sent_at/by, received_at/by, cancelled_at/by/cancel_reason, created_*/updated_*
                    -- T003 Task 5 (migration 20261218000007): كميات فقط؛ القراءة: فرع المصدر دائماً وفرع الوجهة بعد الإرسال؛ لا كتابة لأي دور API
stock_transfer_lines company_id, transfer_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, note, qty_received, received_base_qty, receive_note
                    -- فريد (transfer_id, line_no) و(transfer_id, item_id, batch_id) nulls not distinct؛ كميات فقط؛ تتبع رؤية الرأس
stock_transfer_line_costs company_id, transfer_id, line_id (فريد)، cost_amount numeric(20,2)  -- X: بيانات تكلفة، القراءة بـ inventory.cost.view، تُسقطها audit_strip
stock_counts        company_id, number (فريد)، warehouse_id, branch_id (فرع المخزن عند البدء)، scope jsonb ({kind:'all'} | {kind:'category', category_id} | {kind:'items', item_ids}),
                    status ('in_progress','submitted','posted','cancelled'), note, started_at (لحظة التقاط الرصيد الدفتري: clock_timestamp بعد أقفال الأصناف)، started_by,
                    client_request_id/request_hash (T002-D), submitted_at/by, posted_at/by, cancelled_at/by/cancel_reason, created_*/updated_*
                    -- T003 Task 6 (migration 20261218000009): كميات فقط، بلا أي عمود تكلفة؛ لا جرد مفتوح واحد لكل مخزن بل (مخزن، صنف) على جرد مفتوح واحد (R35، `stock_count_open_items`)؛ القراءة بنطاق فرع المخزن؛ لا كتابة لأي دور API. (كانت الحالة 'review' في المسودة، صارت 'submitted')
stock_count_lines   company_id, count_id, line_no, item_id, batch_id, book_qty_at_start, counted_qty (null = لم يُعدّ)، counted_by, counted_at, moves_after_qty, diff_qty
                    -- فريد (count_id, line_no) و(count_id, item_id, batch_id) nulls not distinct؛ كل الكميات بالوحدة الأساسية؛ moves_after_qty وdiff_qty تُكتبان عند الترحيل فقط
stock_count_record_requests company_id, count_id, request_id (فريد في الشركة)، request_hash, recorded, created_at/by   -- سجل إعادة التنفيذ لـstock_count_record (T002-D)
stock_count_open_items company_id, warehouse_id, item_id, count_id   -- مفتاحه الأساسي (company_id, warehouse_id, item_id): صنف المخزن على جرد مفتوح واحد على الأكثر (R35)؛
                    -- يملؤه البدء (أصناف الورقة) والتسجيل (سطر منشأ في الحال) ويفرغه الترحيل والإلغاء؛ لا كتابة لأي دور API
stock_adjustments   company_id, number, kind ('write_off','reversal'), status ('draft','posted','cancelled','reversed'), warehouse_id, branch_id, reason ('expired','damaged','lost','other'), note,
                    makers uuid[] (من أنشأ المسودة أو عدّل محتواها فعلاً)، version int (يزيد عند كل تغيير محتوى)، content_hash، client_request_id, request_hash, post_request_id, reverse_request_id, doc_date (تاريخ المستند التجاري؛ قرار المالك O32)، posted_at/by, approved_by (member), self_approved,
                    cancelled_at/by, cancel_reason, reverses_id, reversed_by_id (فريد جزئي: عكس واحد لكل مستند), created_at/by, updated_at/by   -- الإتلاف/الهالك (T003 Task 7، O15)
stock_adjustment_lines company_id, adjustment_id, line_no, item_id, batch_id, unit_id, factor, qty, base_qty, reason (الفعلي للسطر), note
                    -- كميات فقط؛ التكلفة في stock_move_costs وstock_adjustment_line_costs
stock_adjustment_line_costs company_id, adjustment_id, line_id (فريد), cost_amount   -- ما أخرجه إتلاف السطر من المخزون بالضبط (مبلغ المحرك)؛ قراءته تشترط inventory.cost.view؛ يُجرَّد من التدقيق
stock_voucher_reasons company_id, direction ('issue','receipt'), name_ar, name_en, account_id (قد يكون null = غير مربوط فلا يُرحَّل به), is_active, created_at/by, updated_at/by
                    -- أسباب إذن الصرف / الإضافة لكل شركة (قرار المالك O26)؛ فريد (company_id, direction, name_ar)؛ يُملأ بست أسباب افتراضية للشركات القائمة (BACKFILL SV-1) والجديدة (trigger مؤجَّل على companies)
stock_vouchers      company_id, number (ISS-<فرع>-n للصرف، ADD-<فرع>-n للإضافة), direction ('issue','receipt'), status ('draft','posted','cancelled'), warehouse_id, branch_id, reason_id, note, doc_date (تاريخ المستند التجاري؛ null في المسودة = يوم الترحيل؛ قرار المالك O32)،
                    client_request_id, request_hash, post_request_id, posted_at/by, cancelled_at/by, cancel_reason, created_at/by, updated_at/by   -- إذن صرف / إضافة يدوي (قرار المالك O25 إلى O28)؛ لا عمود تكلفة
stock_voucher_lines company_id, voucher_id, line_no, item_id, unit_id, factor, qty, base_qty, batch_id (صرف: اختيار المستخدم؛ null = FEFO عند الترحيل), batch_no / expiry_date (إضافة صنف بتشغيلات), note
                    -- كميات فقط؛ التكلفة في stock_voucher_line_costs وstock_move_costs
stock_voucher_line_costs company_id, voucher_id, line_id (فريد), unit_cost_base numeric(30,10) null (تكلفة صريحة للإضافة لكل وحدة أساسية؛ null = المتوسط), cost_amount numeric(20,2) null (ما رحّلته الحركة بالضبط)
                    -- قراءته تشترط inventory.cost.view (policy)؛ العمودان يُجرَّدان من التدقيق؛ لا تظهر التكلفة في أي RPC لمن لا يملك الإذن
```
- «بضاعة في الطريق»: مخزن افتراضي نظامي واحد لكل شركة (`warehouses.kind = 'transit'`) **[قرار تقني]**؛ الإرسال يحوّل إليه والاستلام يحوّل منه، فيبقى منطق الحركات موحداً. **[R19، T003 Task 3 جولة 2]** البضاعة في الطريق **كمية فقط**: ليست جزءاً من `stock_value_base` ولا من كمية التكلفة Q؛ كل حركة إلى المخزن الانتقالي أو منه `cost_amount = 0` ولا تلمس القيمة ولا المتوسط. الإرسال: مدين `goods_in_transit` / دائن `inventory` بمبلغ الصادر؛ الاستلام: مدين `inventory` / دائن `goods_in_transit` بالجزء المتناسب (`p_cost_amount`)، وآخر استلام أو شطب العجز يأخذ المتبقي (التفصيل في 03 §5).
- `stock_balances` يُحدّث فقط من `private.apply_stock_move()` داخل معاملة الترحيل.
- **دقة التكلفة [قرار تقني، T003 Task 3]:** المتوسط `numeric(30,10)` لا `(20,6)` ويُشتق من القيمة: `A = V / Q` (V = `stock_value_base` بخانتين)، فالدفاتر تتطابق مع القيمة بالسنت لا بالتقريب. الكميات تبقى `numeric(20,6)`. المدى المدعوم لثابت الدقة (2): |Q| < 10⁸ بالوحدة الأساسية (خارجه الحد 0.005 + Q×5×10⁻¹¹). `record_id` في `audit.log` فارغ لجداول `item_costs` و`stock_move_costs` و`item_warehouse_settings` (لا عمود `id`).
- **سرية التكلفة:** المتوسط وتكلفة الحركة وقيمة المخزون لا يراها إلا من يملك `inventory.cost.view`؛ لا يحمل أي جدول أو view أنشأته T003 عمود تكلفة لمن لا يملكه. `private.audit_strip` يحذف مفاتيح التكلفة الستة (`avg_cost_base, last_cost_base, unit_cost_base, cost_diff_amount, stock_value_base, cost_amount`) بالاسم لكل الجداول (أسماء محجوزة) من صفوف `audit.log` لأن `audit_log_list` لمن يملك `audit.view` فقط.

## 3. المبيعات ونقطة البيع (PRD 04)

```text
customers           company_id, code, name, phone, address, price_list_id, currency,
                    credit_limit numeric null, payment_terms_days int null,
                    all_branches bool default true, is_cash_customer bool, is_active, notes
                    unique(company_id, lower(code)) · عميل نقدي واحد لكل شركة (`customers_one_cash_uq`) ومفتوح لكل الفروع بالجنيه وبلا حد ائتمان · فهرس GIN pg_trgm على name
                    -- M5 (20270121000005): customer_type ('individual','company') not null default 'individual', tax_number (≤ 40),
                    -- commercial_registration (≤ 60), national_id (≤ 40), contact_name (≤ 200), email (≤ 254)، كلها nullable بقيود M3 (والأرقام الثلاثة بأرقام لاتينية فقط)؛ النقدي فرد بلا أرقام
                    -- (customers_cash_identity_check)؛ فهرسان على (company_id, private.customer_identity_key(...)) لتنبيه التكرار؛
                    -- authenticated يقرأ الأعمدة كلها ما عدا national_id (صلاحية أعمدة، لا SELECT على الجدول)؛ يُقرأ بـcustomer_national_id
customer_branches   customer_id, branch_id   -- pk(company_id, customer_id, branch_id)؛ المجموعة الفارغة = كل الفروع
sales_quotes        company_id, branch_id, number ('QUOTE-<branch>-<000001>' عند الإنشاء), customer_id, quote_date, valid_until null,
                    currency, price_list_id null, price_rate null, status ('draft','sent','accepted','rejected','converted'),
                    invoice_discount, subtotal, discount_total, tax_total, total, notes, client_request_id null, request_hash
                    unique(company_id, number); unique(company_id, client_request_id) where not null
sales_quote_lines   company_id, quote_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price null, gross,
                    discount, header_discount, tax_id null, tax_rate null, tax_inclusive null, net, tax_amount, line_total
sales_invoices      company_id, branch_id, warehouse_id, number null حتى الترحيل ('INV-<branch>-<000001>'), invoice_date null, due_date null,
                    customer_id, price_list_id null, currency, price_rate null (سعر الدولار الذي حُلّت به أسعار القائمة المحوَّلة عند الحفظ)، exchange_rate null (يثبت عند الترحيل لفاتورة USD),
                    invoice_discount, subtotal, discount_total, tax_total, total, total_base null,
                    paid_amount, balance_due, change_amount (الباقي بالجنيه مقابل دفعة دولار),
                    status ('draft','posted','cancelled'), origin ('backoffice','pos'), quote_id null,
                    draft_payments jsonb null (مسودة فقط), notes, client_request_id null, request_hash, approved_by null,
                    journal_entry_id, cogs_entry_id null, posted_at, posted_by, cancelled_at, cancelled_by, cancel_reason,
                    reversal_entry_id, cogs_reversal_entry_id
                    unique(company_id, number) where not null; unique(company_id, client_request_id) where not null; unique(company_id, quote_id)
                    check: status <> 'posted' or paid_amount + balance_due = total
                    -- أعمدة نقطة البيع (migration 20270112000006): terminal_id→pos_terminals, shift_id→pos_shifts, cashier_member_id→company_members, client_created_at،
                    -- pos_shift_client_uuid (وردية الجهاز؛ تُربط بـshift_id حين تصل الوردية). قيد `sales_invoices_pos_fields_ck`: كلها null ما لم يكن origin = 'pos'.
                    -- فاتورة الجهاز: `id` = client_uuid الجهاز (لا عمود client_uuid ولا share_token؛ رمز المشاركة في private.share_links)
sales_invoice_lines company_id, invoice_id, line_no, item_id, item_unit_id, qty, factor, base_qty, unit_price,
                    list_price null (سعر القائمة المحلول عند الحفظ ومجمَّد، null = لا سعر), gross, discount,
                    header_discount (حصة خصم الفاتورة بالسنت، أكبر باقٍ), tax_id null, tax_rate null, tax_inclusive null,
                    net, tax_amount, line_total, batch_id null (الدفعة التي سمّاها المستخدم), weight_from_barcode bool
sales_invoice_line_batches company_id, invoice_id, line_id, item_id, batch_id, base_qty      -- توزيع FEFO عند الترحيل
sales_returns       (T004 Task 3) company_id, branch_id, warehouse_id (المخزن الذي عادت إليه البضاعة), original_invoice_id null (null = مرتجع بلا فاتورة ومعتمد),
                    number (RET)، return_date، customer_id، price_list_id null، currency، price_rate null، exchange_rate، invoice_discount، subtotal، discount_total،
                    tax_total، total (> 0)، total_base، cash_refund (المردود من صندوق/بنك)، balance_credit (المخصوم من رصيد العميل) [cash_refund + balance_credit = total]،
                    status ('posted' فقط: لا مسودة ولا إلغاء)، notes، client_request_id (إلزامي) + request_hash (md5 للحمولة بلا request_id)، approved_by null
                    (إلزامي إن لم تكن فاتورة)، journal_entry_id (قيد الإيراد)، created_at/by
                    unique(company_id, number), unique(company_id, client_request_id)   -- صفوف لا تتغير (المحرس نفسه المستعمل في document_payments)
                    -- لا عمود لقيد التكلفة عمداً: قيد التكلفة (source 'sales_return_cogs') منفصل ومخفي عمّن لا يملك inventory.cost.view (يُستدل عليه بالمصدر لا بعمود يكشفه)
sales_return_lines  company_id, return_id, line_no, original_line_id null (null = مرتجع بلا فاتورة)، item_id, item_unit_id, qty, factor, base_qty, unit_price, list_price,
                    gross, discount, header_discount, discount_net (حصة الخصم بلا ضريبة، أساس الطرف 4122)، tax_id/tax_rate/tax_inclusive، net, tax_amount,
                    line_total (= net + tax_amount)، batch_id null (الدفعة التي سمّاها المستخدم لكامل السطر؛ تقسيم `batches:[{batch_id, qty}]` وتشغيلات العودة الفعلية من حركات المخزون بـ source_line_id)
                    -- كل مبلغ في السطر تراكمي: round(الأصل × الكمية المرتجعة تراكمياً ÷ المباعة، 2) − ما أخذته المرتجعات السابقة، فمجموع الأجزاء = الأصل بالسنت
document_payments   company_id, branch_id, document_type ('sales_invoice','sales_return','purchase_invoice','purchase_return'),
                    document_id, line_no, method ('cash','bank','credit','cash_usd'), cash_account_id null (null تماماً لـ credit),
                    currency, amount, rate, amount_base, change_amount, reference, attachment_path
                    unique(company_id, document_type, document_id, line_no)   -- صفوف تُنشأ عند الترحيل فقط ولا تتغير
customer_openings   (T004، migration 20270113000005) id, company_id, customer_id, branch_id, status ('posted','undone'), entry_date, currency ('SDG','USD'),
                    amount > 0 (بعملة العميل), exchange_rate > 0 (= 1 للجنيه), amount_base > 0 (بالجنيه: سطر opening_balance 3214), line_count (1..200),
                    journal_entry_id→journal_entries, client_request_id (إلزامي) + request_hash (md5)، created_at/by,
                    undone_at, undone_by, undone_reason (≤ 400), undo_entry_id→journal_entries
                    unique(company_id, client_request_id) · unique(company_id, customer_id) where status = 'posted'   -- رصيد افتتاحي حيّ واحد لكل عميل
                    check: (status = 'undone') = (undone_at is not null)
customer_opening_lines company_id, opening_id, line_no (1..200 = رقم سطر قيد المدين)، amount > 0, due_date null (null = تاريخ الافتتاح + شروط العميل، O38), reference (≤ 60)
                    pk(company_id, opening_id, line_no)
                    -- RLS مفروضة؛ القراءة لمن له accounting.opening أو sales.customers.view ويصل إلى فرع الافتتاح؛ بلا منح كتابة (الكتابة من customer_opening_set / customer_opening_undo فقط)
```
- **أرصدة العملاء الافتتاحية [T004، O38/O39]:** كل سطر في `customer_opening_lines` دين مسمّى (`debit`) في القاعدة الواحدة `private.customer_open_items` (التي تقرؤها `check_credit` و`report_ar_aging`)، يستحق في `due_date` أو، إن غاب، في تاريخ الافتتاح + `payment_terms_days`؛ ومن غير شروط لا استحقاق فلا تأخير. التحصيل التلقائي يسدد **الأقدم أولاً** بما فيها الافتتاحي.
- **الديون المسمّاة [T004، migration 20270113000014]:** العرض `private.settlement_customer_debits` (`security_invoker`، `revoke all` من كل أدوار API) يعرض كل سطر مدين لعميل في `journal_lines` (`party_type = 'customer'`) بالأعمدة `id, company_id, party_id, currency, exchange_rate, total, is_open`؛ و`is_open` = القيد مرحَّل وليس عكساً ولا فاتورة مبيعات، والسطر مدين، وللعميل بالدولار سطر دولار. سجّل بصف `('customer_debit', 'private.settlement_customer_debits', 'customer')` في `private.settlement_sources` فيستعمله `private.allocate_settlement` نفسه (قفل السطر، `exceeds_open`، فرق الصرف). إلغاء سند القبض يحرّر الصفوف. trigger على مسودة السند يمنع `document_type = 'customer_debit'` في `draft_allocations` إلا من `customer_receipt_post`.

- **فواتير المبيعات [قرار تقني، T004 Task 2]:** RLS مفعّلة ومفروضة على الجداول الستة بسياسة SELECT فقط ولا كتابة إلا عبر RPC (`sales_invoice_save_draft/post/cancel`, `sales_quote_save`, `sales_quote_to_invoice`). المسودة لا تحرّك مخزوناً ولا تأخذ رقماً؛ الترحيل يأخذ رقم `INV` ويقيّد قيد الإيراد (مصدر `sales_invoice`) وقيد التكلفة (مصدر `sales_invoice_cogs`) في معاملة واحدة. الإيراد يُقيَّد بالإجمالي قبل الخصومات الصريحة (بعد استبعاد الضريبة) `Cr sales`، وخصم السطر وحصة خصم الفاتورة `Dr sales_discount` (4122) (قرار O34)، فصافي الإيراد لا يتغير ويظهر الخصم في حسابه. `list_price` يُحلّ عند الحفظ ولا يُعاد حلّه عند الترحيل؛ الخصم الفعلي يُقاس عليه (TRD 03 §6). الموافقات مربوطة بأرقام المسودة ونسخة `updated_at`. الفاتورة المرحّلة ومدفوعاتها لا تتغير إلا بالإلغاء (`status`/`cancel_*`/`*_reversal_entry_id`). `private.settlement_sales_invoices` مسجَّل في `private.settlement_sources` تحت `sales_invoice` فتُخصَّص السندات عليه، والفاتورة المسدَّدة لا تُلغى. لا يُرجع أي RPC تكلفة، و`cogs_entry_id` لمن يملك `inventory.cost.view` فقط.


نقطة البيع (migration 20270112000006؛ كل الجداول RLS مفروضة وقراءة فقط للدور API، والكتابة عبر RPC):
```text
pos_shifts          id = client_uuid الجهاز، company_id, branch_id, terminal_id, cash_account_id (درج الفرع: صندوق الجنيه), cashier_member_id,
                    status ('open','closed'), opened_at, opening_cash, closed_at, closed_by_member_id, counted_cash, expected_cash,
                    device_expected_cash, refund_cash (مردودات الجنيه النقدية في نافذة الوردية), late_cash (نقد مبيعات رُحّلت بعد الإغلاق)،
                    over_short_entry_id→journal_entries
                    unique(company_id, terminal_id) where status = 'open'   -- وردية مفتوحة واحدة لكل جهاز
                    check: status = 'open' or (closed_at, counted_cash, expected_cash not null)
pos_cash_movements  id = client_uuid الجهاز, company_id, branch_id, terminal_id, shift_id null (حتى تصل الوردية)، shift_client_uuid, kind ('in','out'),
                    amount > 0, reason, member_id, counter_account_id→accounts (الطرف المقابل للدرج: حساب مصروف أو صندوق جنيه آخر)، journal_entry_id,
                    client_created_at
pos_shift_refund_claims payment_id pk→document_payments, company_id, branch_id, shift_id, return_id→sales_returns, amount
                    -- ما يحتسبه الإغلاق من مردودات نقدية لوردية بعينها
pos_quick_buttons   company_id, branch_id null (null = كل الفروع), item_id, item_unit_id null, position (0..999), label (≤ 40)
sync_batches        company_id, branch_id, terminal_id, member_id (العضو المسجَّل في الجهاز), received_at, documents, posted, duplicates, rejected
sync_issues         company_id, branch_id, terminal_id, batch_id null, doc_type ('invoice','shift','cash_movement','shift_close'), client_uuid,
                    kind ('rejected' = لم يُرحَّل ويحتفظ بالحمولة، 'review' = رُحّل ويحتاج نظراً), status ('open','resolved','discarded'),
                    error_code (^[A-Z][A-Z_]{0,63}$), error_detail jsonb, payload (آخر نسخة رُحّلت أو جُرّبت), device_payload (ما أرسله الجهاز، لا يتغير),
                    uploader_member_id (من رُفع بجلسته؛ تُحاكم إعادة المحاولة باسمه), invoice_id null,
                    resolved_at, resolved_by_member_id, resolution ('retry','discard','attached','reviewed','superseded'), resolution_note (1..400)
                    unique(company_id, doc_type, client_uuid, kind)
                    -- قيود: الإهمال (discard) لا يكون إلا لـrejected، و'reviewed' لا يكون إلا لـreview، و'superseded' (T004 migration 20270113000012) لـrejected فقط
                    -- (`sync_issues_superseded_ck`)؛ إهمال فاتورة rejected يتطلب resolution_note؛ (status = 'open') = (resolved_at is null)
                    -- فهارس (migration 20270113000016): `sync_issues_done_idx (company_id, resolved_at desc, id desc)` و`sync_issues_done_branch_idx (company_id, branch_id, resolved_at desc, id desc)`، كلاهما جزئي `where status <> 'open'` كما يكتبه استعلام تبويب «منتهية» تماماً (الترتيب `resolved_at desc, id desc` بلا Sort، وصفحة المفتاح `resolved_at < $before` مدى على الفهرس)
private.share_links id, company_id, token text unique (^[A-Za-z0-9_-]{43}$ = 32 بايت base64url), document_type ('sales_invoice','sales_return','customer_receipt','sales_quote' — migration 20270113000021),
                    document_id, created_at/by→company_members, revoked_at, revoked_by (null ما لم يوجد revoked_at), expires_at null
                    -- (migration 20270112000005) في مخطط private: لا منح لأي دور API؛ تُكتب وتُقرأ عبر `share_link_create` و`share_link_revoke` و`public_document_view` ودالة `private.register_share_token` (رمز صنعه جهاز بلا اتصال) فقط
storage (حاويات خاصة): `document-attachments` (2 MB؛ webp/jpeg/png/pdf؛ migration 20270123000023 مع جدول `document_attachments`) و`item-images` (300 KB؛ 20270123000011) و`payment-attachments` (5 MB؛ migration 20270112000007، قراءتها بالفرع منذ 20270113000019) و`company-logos` (200 KB؛ png/jpeg/webp؛ تنشئها migration 20270113000020 بسياستي insert بـ`settings.manage` وselect لعضو الشركة، بلا update ولا delete). عمود `companies.logo_path` يضبطه `company_update_settings` فقط. أعمدة هوية الشركة (M3، migration 20270121000003) `legal_name`, `name_en`, `tax_number`, `commercial_registration`, `address`, `city`, `country`, `phone`, `email` (كلها nullable، بقيود قص وطول ومنع محارف التحكم وفواصل الأسطر والفقرات (U+2028، U+2029) وbidi، والهاتف والبريد بنمطيهما) يكتبها `company_profile_update` فقط، ويقرؤها كل عضو نشط كبقية صف الشركة.
private.pos_item_touches company_id, item_id, touched_at   -- pk(company_id, item_id)؛ تختمها triggers على جداول الصنف (والحذف أيضاً) فيجد `pos_delta` الأصناف المتغيرة
```
- **المبيعات ونقطة البيع في company_members [T004]:** الأعمدة `pos_pin_hash` و`pos_pin_failed_count` (≥ 0) و`pos_pin_locked_until` (migration 20270112000006) رمز بيع **منفصل** عن رمز الاعتماد (`pin_hash` وعدّاده): خطأ الرمز الحالي في `pos_pin_set` يزيد عدّاد رمز البيع وحده.
- **إعدادات T004 (بلا أعمدة جديدة، كلها داخل `settings jsonb`):** (1) `companies.settings.allow_negative_stock`: **القرار O37** (migration 20270113000001) الافتراضي «غير مسموح»؛ `onboarding_create_company` يكتب `false` للشركة الجديدة، وBACKFILL N5-1 كتب `false` للشركات التي يغيب مفتاحها (من لها المفتاح لا يُمَس)، فلم يعد غياب المفتاح يعني «مسموح» في البيانات. (2) `branches.settings.max_discount_pct`: حد خصم الفرع، رقم JSON من 0 إلى 100 بخانتين عشريتين كحد أقصى، يكتبه `branch_upsert` (migration 20270113000003)؛ غيابه = 0؛ يقرؤه ترحيل المبيعات ونقطة البيع والجهاز (من `branch.settings` في bootstrap/delta). (3) `companies.settings` يكتب `company_update_settings` (migration 20270113000004، إذن `settings.manage`) ثلاثة مفاتيح: `whatsapp_template {invoice?, sales_return?, customer_receipt?, statement?, reminder?}` (نص 1..1000 حرف بمتغيرات محدودة)، و`scale_barcode {prefixes?, item_code_length?, value_kind?, decimals?}`، و`receipt {width? (58|80), footer? (≤ 300)}`؛ كل مفتاح يستبدل قيمته كاملة، وnull يحذفه.

### 3.x التسليم (T012، migration 20270126000002)

- أعمدة: `sales_invoices.delivery_mode` (`immediate`|`later`)، `warehouse_id` في سطور الفاتورة وعرض السعر والمرتجع (فارغ = مخزن المستند)، `sales_returns.undelivered`.
- `stock_reserved` (مخزن، صنف): المحجوز بالوحدة الأساسية؛ المتاح = الرصيد − المحجوز.
- `sales_line_reservations`: لكل سطر فاتورة لاحقة المبيع والمسلَّم والملغى والباقي (عمود محسوب)، و`sales_line_reservation_costs` تكلفته المجمّدة (لمن يملك `inventory.cost.view`).
- `stock_reservation_moves` و`stock_reservation_move_costs`: سجل الحجز وفكّه، للإضافة فقط. الحجز ليس حركة مخزنية، و`stock_moves` تبقى سجل ما يدخل المخزن ويخرج منه.
- `delivery_notes` و`delivery_note_lines`: الأذون المرقّمة (`later`، و`immediate` لورقة الفاتورة الفورية). `sales_invoice_deliveries`: حالة تسليم الفاتورة (`none`|`partial`|`done`).
- كلها تُقرأ تحت RLS وتكتبها الدوال وحدها.

## 4. المشتريات (PRD 05)

```text
suppliers           company_id, code, name, phone, address, currency, payment_terms_days, is_active,
                    tax_number, commercial_registration, contact_name, email               -- M6 (20270121000006)
supplier_bank       company_id, supplier_id unique, bank_name, bank_account_no, iban, bank_changed_at, bank_changed_by, bank_first_entry
                    -- محمي purchases.suppliers.manage أو purchases.payment.post (M6، 20270121000006)
purchase_orders     company_id, branch_id, number, supplier_id, order_date, currency, exchange_rate, status, totals
purchase_order_lines ...
purchase_invoices   company_id, branch_id, warehouse_id, number, supplier_invoice_no, invoice_date,
                    supplier_id, currency, exchange_rate, subtotal, discount_total, tax_total,
                    extra_costs_total, total, total_base, paid_amount, balance_due, status, notes
purchase_invoice_lines invoice_id, item_id, item_unit_id, qty, unit_cost, discount, tax_id,
                    batch_no, expiry_date, production_date, allocated_extra_cost_base, line_total
purchase_invoice_extra_costs invoice_id, description, amount, account_id
purchase_returns / purchase_return_lines   (+ batch_id إلزامي للمتتبعة)
-- M7 (20270121000007): party_snapshot jsonb null على sales_invoices وsales_returns وsales_quotes وpurchase_invoices وpurchase_returns
-- وpurchase_orders وvouchers (طرف عميل أو مورد): العميل / المورد كما كان يوم إصدار المستند. يكتبه المشغّل party_snapshot وحده
-- (private.party_snapshot_stamp) من private.customer_party_snapshot / private.supplier_party_snapshot (الشكل v1: الاسم والرمز والنوع والرقم
-- الضريبي والسجل التجاري وجهة الاتصال والهاتف والبريد والعنوان؛ أبداً لا الرقم الوطني ولا بيانات البنك: قيد <table>_party_snapshot_check).
-- يُكتب عند الترحيل (posted_at) وعند إدراج المرتجعات وعند خروج العرض وأمر الشراء من المسودة، ولا يتغيّر بعد الترحيل (DOCUMENT_NOT_DRAFT
-- {reason:'party_snapshot_immutable'})؛ المسودة null والقراءة تعود إلى بيانات الطرف الحالية. أمر الشراء الملغى من المسودة مباشرة
-- (purchase_order_close: مسودة -> ملغى) لم يُرسَل قط فيبقى null.
```

### 4.x استلام المشتريات (T013، migration 20270130000001)

- `purchase_invoice_lines.warehouse_id`: مخزن السطر؛ فارغ = مخزن الفاتورة. القراءة دائماً `coalesce(line.warehouse_id, invoice.warehouse_id)`.
- `receipt_notes` و`receipt_note_lines`: إذن مرقّم `GRN-<الفرع>-000001` لفاتورة واحدة في مخزن واحد. `kind`: `immediate` ورقة فاتورة دخلت بضاعتها معها (بلا قيد ولا حركة خاصة بها، وواحدة لكل فاتورة ومخزن)، و`later` للجزء التالي ولا يكتبه شيء بعد. `status`: `posted` ثم `reversed` مرة واحدة.
- الحارس `private.purchase_document_guard` يمنع كل تعديل غير المسمّى في معاملات المشغّل، والحذف.
- كلها تُقرأ تحت RLS (قسراً) وتكتبها الدوال وحدها، وتخفيها `audit_log_list` كاملة عمن لا يملك `inventory.cost.view`.

### 4.y الاستلام اللاحق (T013، migrations 20270131000001 إلى 20270131000005)

- `purchase_invoices.receipt_mode`: `immediate` (كل ما سبق) أو `later`؛ `expected_arrival_date` للاحقة وحدها؛ `transit_account_id` حساب المفتاح `purchases_in_transit` لحظة الترحيل، وكل قيد لاحق للفاتورة يقرؤه منها.
- `purchase_line_receipts`: صف لكل سطر من فاتورة لاحقة مرحّلة، بالوحدة الأساسية: `ordered_qty = received_qty + short_qty + open_qty` دائماً (`short_qty` صفر حتى المطالبات). يقرؤه من يستلم في الفرع، أو من يقرأ المشتريات.
- `purchase_line_costs`: مال السطر نفسه (`goods_total/transit`, `expense_total/transit`) لمن يملك `inventory.cost.view` وحده. `purchase_invoice_receipts`: حالة الفاتورة `none/partial/done` وكمياتها، كل سطر بوحدته. `receipt_note_line_costs`: ما حمله كل سطر إذن.
- **الثابت:** رصيد 1144 = Σ (`goods_transit + expense_transit`) بالقرش بعد كل مستند، ويصير صفراً حين يصل كل شيء. لا يكتب عليه غيرها: لا سند يدوي ولا رصيد افتتاحي ولا ربط (`account_mapping_set`).
- `purchase_order_lines.in_transit_qty`: ما فُوتر لاحقاً ولم يصل. المنتظر من الأمر = `qty - received_qty - in_transit_qty`.
- إلغاء الفاتورة (بعد إلغاء أذونها) يحذف صفوفها الثلاثة؛ والسجل يحفظها.

### 4.z المطالبات على الموردين (T013، migrations 20270202000001 إلى 20270202000004)

- `purchase_claims` (رقم `CLM-<الفرع>-000001`) و`purchase_claim_lines`: ما لن يصل من فاتورة لاحقة، بسببه (`missing`, `damaged`). المبالغ بعملة الفاتورة وسعرها، والضريبة بجانبها. `status`: `open` ثم `settled`، أو `cancelled`. `claims_account_id` حساب المفتاح `supplier_claims` لحظة المطالبة، وكل قيد لاحق لها يقرؤه منها.
- `purchase_claim_settlements`: رد المورد، كله أو جزء منه (`accepted`, `rejected`)، بترتيب `line_no`؛ تُلغى الأخيرة وحدها. القبول يصدر صفًا في `purchase_returns` نوعه `claim_credit` يسمّي تسويته (`claim_settlement_id`)، وهو وحده من أنواعها يُلغى، بإلغاء التسوية.
- `purchase_cost_spreads` و`item_value_shifts`: أثر كل مبلغ وُزّع على ما وصل (إشعار سعر، نقل ما فُقد): كم أخذ المخزون وكم أخذت تكلفة المبيعات، ليعود كل جزء من حيث ذهب عند الإلغاء. ومصدر رابع في `item_value_shifts` منذ `20270206000002`: `receipt_note`، صف لكل صنف حين يُلغى إذن استلام بعد مصروف متأخر: `received_amount = cogs_amount` = ما عاد من 5111 بإشارة سالبة، و`inventory_amount` صفر. نصيب إشعار السعر ليس فيه. تقرؤه ربحية الأصناف منذ `20270207000003` (5ب)، ولا تعرضه بطاقة الصنف.
- **الثابتان:** رصيد 1156 = Σ `open_base` للمطالبات القائمة بعد كل مستند، ولا يكتب عليه غيرها (لا سند ولا رصيد افتتاحي ولا ربط). ومجموع حصص الفاتورة من المرتجعات والمطالبات = إجماليها بالقرش حين لا يبقى منها شيء.
- كلها تُقرأ تحت RLS (قسراً) لمن يقرأ المشتريات ويرى التكلفة، وتكتبها الدوال وحدها. أمين المخزن لا يقرأ منها صفًا: يرى `short_qty` فقط.

### 4.zz مصاريف الاستيراد وتوزيعها (T013، الجزء 4أ، migrations 20270203000001 إلى 20270203000005)

- `purchase_invoices.is_import` و`incoterm` و`bill_of_lading` و`customs_declaration_no`: تكتبها `purchase_import_set` وحدها. يحرس المشغّل `import_guard` أن تكون بالدولار، تُستلم لاحقًا، بلا ضريبة ولا مصاريف بداخلها.
- `accounts.import_basis` (`value`, `quantity`, `weight`): الحساب حساب مصروف استيراد **إذا كان غير فارغ**، لا بكوده. عند كل شركة مجموعة بأول كود خالٍ من 512 إلى 519، وفيها عشرة حسابات حساسة للتكلفة، بلا مفتاح نظام.
- `private.expense_distributions` (رقم `EXD-<الفرع>-000001`) و`_sources` (المصروف = **سطر قيد** مدين على حساب استيراد في قيد يدوي أو سند) و`_shares` (نصيب كل سطر من الفاتورة). `posted` ثم `cancelled`؛ والتعديل مستند جديد يسمّي ما حلّ محله (`replaces_id`).
- القيد: مدين 1144 / 1141 / 5111 (أو 5113 إن لم يبق من الشحنة شيء)، دائن حسابات المصاريف بفروعها. نوعه `expense_distribution`، وفرق الإلغاء `expense_distribution_adjust`.
- **الثوابت:** الموزَّع من سطر لا يزيد على مدينه؛ مجموع المصادر = المبلغ = مجموع الأجزاء؛ أنصبة كل مصدر = مبلغه بالقرش؛ ولا ينزل رصيد حساب المصروف في فرعه تحت الصفر بسبب توزيع، في يومه ولا بعده.
- الجداول الثلاثة في `private`، بلا منحة لأحد: تُقرأ بالدالة `expense_distributions_read` لمن يقرأ المشتريات ويرى التكلفة. وأثرها في السجل حدث على الفاتورة، يُخفى عمّن لا يرى التكلفة.

### 4.zzz فاتورة مصروف الاستيراد (T013، الجزء 4ب، migrations 20270205000001 إلى 20270205000008)

- `purchase_expenses` (رقم `IEX-<الفرع>-000001`): مصروف استيراد على مورد: الحساب والمورد والفرع والعملة والسعر، و`amount` و`tax_amount` بعملتها، و`amount_base` و`tax_base` بالجنيه، و`expense_date` و`document_date` و`due_date`. `known_due_date` عمود مولَّد: اليوم الذي يُحسب منه التأخر. `posted` ثم `cancelled`.
- RLS مفعّلة ومفروضة، و`select` وحده لـ`authenticated` بقاعدة فواتير المشتريات نفسها (الفرع، ورؤية التكلفة، وتسجيل الفواتير أو أوامر الشراء)؛ الكتابة بالدالتين وحدهما.
- القيد: مدين حساب المصروف و1154، دائن المورد (2111)، نوعه `purchase_expense`، كله في فرع الفاتورة. ولا يُعكس بـ`journal_reverse`. **نص القيد** كنص قيد فاتورة المشتريات: «فاتورة مصروف IEX-… - رقم المورد» ولا شيء غيره، لأنه يظهر في كشف المورد وعلى ورقه؛ والدولارات والبيان في `memo` سطر المصروف وحده، ومنه يقرؤهما تقرير المصاريف غير الموزعة.
- `accounts.import_customs`: حساب الجمارك، واحد لكل شركة؛ لا ضريبة منفصلة عليه. الكتلة `BACKFILL T13-CUSTOMS` تعلّمه عند الشركات القائمة بلا صف في السجل.
- المصروف المدفوع من خزينة سند مصروف في `vouchers`، بلا جدول جديد.


## 5. الموارد البشرية (PRD 06)

```text
departments         company_id, name_ar
employees           company_id, branch_id, department_id, code, full_name, phone, job_title,
                    hire_date, end_date, status, pay_method, bank_ref, member_id null, notes
employee_salary     company_id, employee_id, effective_from, basic numeric, currency   -- محمي hr.payroll.view
employee_identity   company_id, employee_id unique, id_type ('national_id','passport','residence'), id_number,
                    id_expiry, nationality, date_of_birth, gender ('male','female'), social_insurance_no
                    -- فريد: (الشركة، private.identity_doc_key = النوع والرقم، والجواز مع الجنسية؛ جواز بلا جنسية لا يُقارن)، (الشركة، رقم التأمين)
                    -- محمي hr.employees.manage + فرع الموظف (M4، 20270121000004)
pay_components      company_id, code, name_ar, kind ('allowance','deduction','employer_contribution'),
                    calc ('fixed','percent_of_basic'), default_value, account_id, liability_account_id
employee_components company_id, employee_id, component_id, value, effective_from, effective_to
attendance_days     company_id, employee_id, day date, status ('present','absent','leave','late','off'),
                    late_minutes, overtime_hours, leave_type_id, source ('manual','import'), recorded_by
                    unique(employee_id, day)
leave_types         company_id, name_ar, is_paid, annual_days
leave_balances      company_id, employee_id, leave_type_id, year, entitled, used
employee_advances   company_id, employee_id, number, amount, installment_amount, start_month date,
                    status, voucher_id
advance_installments advance_id, month date, amount, status ('scheduled','deducted','postponed'), payroll_line_id
payroll_runs        company_id, branch_id null, month date, number, status ('draft','approved','paid','cancelled'),
                    exchange_rate, totals jsonb, approved_by, approved_at
payroll_lines       run_id, employee_id, branch_id, basic, allowances, deductions, absence_deduction,
                    advance_deduction, overtime, adjustments, net, details jsonb
payroll_adjustments line_id, amount, reason
hr_settings         company_id, absence_divisor int default 30, late_rule jsonb, overtime_rate numeric
```
- كل جداول الرواتب: سياسة `select` بشرط `has_permission('hr.payroll.view')`. `attendance_days` تُقرأ بإذن `hr.attendance.manage` أو `hr.payroll.view`.

## 6. الاشتراكات والمنصة

```text
plans               code, name, max_branches, price_monthly, currency, is_active    -- بلا company_id
subscription_events company_id, event ('activated','extended','suspended','note'), plan_code,
                    period_start, period_end, amount, payment_note, created_by (platform admin)
```
- `companies.status` يُحدّث فقط عبر RPCs المنصة. الدالة `private.company_write_allowed(company)` تحسب الحالة الفعلية من التواريخ (بلا `pg_cron`).

## 7. الاستيراد

```text
import_jobs         id, company_id, kind, file_name (≤ 200)، row_count, status ('validated','applied','failed'),
                    rows_hash (md5 للصفوف)، client_request_id (request_id)، errors jsonb, result jsonb,
                    created_at, created_by                          -- unique (company_id, id)
```
- الواجهة تقرأ الملف وترسل صفوفاً JSON إلى `import_<kind>_validate` ثم `import_<kind>_apply`. **[قرار تقني]** حد الصفوف يتبع نوع الاستيراد: استيراد الأصناف `import_items_*` حتى **2000 صف و30000 «مدخل»** (أصناف + وحدات + باركودات + أسعار) للاستدعاء الواحد، لأن كل صف مكتوب يُدقَّق (~0.1 مللي ثانية) ويجب أن يكتمل التطبيق بثوانٍ قليلة (TRD 03 §5.7)؛ الملف الأكبر يُقسَّم على استدعاءات.
- صف واحد في `import_jobs` لكل استيراد **مطبَّق** (`kind = 'items'`، و`kind = 'price_bulk'` لتحديث الأسعار الجماعي بمفتاح طلب — موجة الإصلاح الأخيرة DB I-5: `row_count` عدد الأسعار المتغيرة و`rows_hash` بصمة النطاق والنسبة؛ الحالتان `validated` و`failed` والعمود `errors` محجوزة لمراحل لاحقة ولا يكتبها الاستيراد الحالي)؛ التحقق (`validate`) لا يكتب. `unique (company_id, kind, client_request_id)` للمفتاح الاختياري (إعادة إرسال بلا تكرار). `result` أعداد فقط (صفوف، أصناف، تصنيفات، وحدات، باركودات، أسعار) بلا أي رقم تكلفة.
- RLS مفروضة (`force`): القراءة لمن له `inventory.items.manage`؛ لا منح كتابة مباشرة (الكتابة من الـRPC فقط)؛ مشغّل التدقيق مفعّل، وحدث `import_items_apply` يذكر الأعداد فقط.
- **تاريخ المستند المخزني (قرار المالك O32، حكم المراقب S15):** عمود `doc_date date` في `stock_vouchers` و`stock_adjustments` (للعكس تاريخه هو) و`stock_transfers` (تاريخ الإرسال) مع `receive_date` في `stock_transfers`؛ المسودة بلا تاريخ = null (يُحسب يوم الترحيل/الإرسال بتوقيت الشركة). قيود: `stock_adjustments_doc_date_chk` (`posted_at is null or doc_date is not null`)، `stock_transfers_doc_date_chk` (`sent_at is null or doc_date is not null`)، `stock_transfers_receive_date_chk` (`(received_at is null) = (receive_date is null)` و`receive_date >= doc_date`)؛ والصفوف الموجودة تُملأ بتاريخ الشركة لطابعها الزمني الحقيقي (التدقيق لا يتأثر). `stock_moves.move_date` وتاريخ القيد (`journal_entries.entry_date`) = تاريخ المستند؛ أما `created_at` و`posted_at`/`sent_at`/`received_at` وسجل التدقيق فتبقى الأوقات الحقيقية.
- **حارس تاريخ المستند (قرار المالك O33، حكم المراقب S16):** فهرس جزئي `stock_counts_posted_idx (company_id, warehouse_id, posted_at) where status = 'posted'` لأحدث جرد مُرحَّل في مخزن؛ ولا أعمدة جديدة (يوم الجرد = `posted_at` بتوقيت الشركة، وتاريخ الافتتاحي من حركة `opening` غير المعكوسة). حركة المستند بتاريخ سابق تُختم بـ`move_date` = نهاية ذلك اليوم بتوقيت الشركة ناقص ميكروثانية (ترتيب الإرسال قبل الاستلام)؛ اليوم يحتفظ بالطابع الحقيقي. الدالة `private.stock_doc_date_errors` (لا تُستدعى من API ولا تتغير توقيعات RPC).
- فهارس T003 Task 8 الجزئية للتقارير: `stock_transfers_sent_idx (company_id, sent_at, id) where status = 'sent'` (البضاعة في الطريق)، `batches_company_expiry_idx (company_id, expiry_date) where expiry_date is not null` (الصلاحية)، `stock_balances_negative_idx (company_id, warehouse_id, item_id) where qty < 0` (المخزون السالب)، و(R39) `stock_moves_sale_idx (company_id, item_id, move_date desc) include (warehouse_id) where move_type = 'sale'` (الراكد) و`stock_moves_writeoff_idx (company_id, move_date) where move_type in ('write_off','write_off_reversal')` (الإتلاف). و(الجولة 2) `stock_moves_line_idx (company_id, source_line_id) where move_type in ('count_adjust','write_off','write_off_reversal')` (تكلفة سطر الجرد وازدواج الإتلاف وعكسه). تفرّد اسم الوحدة: `units_company_name_ci_uq on units (company_id, lower(private.trim_ws(name_ar)))` (بلا اعتبار لحالة الأحرف وبعد تقليم كل الفراغات وعلامات الاتجاه، لا U+0020 وحده).
- **حجم التدقيق (m-13):** يُسجَّل صف تدقيق تقريباً لكل صف كتالوج مكتوب (استيراد بالحدّين الأقصيين ≈ 24 ألف صف؛ استيراد ثانٍ ضعفها) فيجب أن يشمل تخطيط الإطلاق نمو `audit.log` وسياسة الاحتفاظ.
- **حجم التدقيق مقيساً (T005 Task 13، الحزمة المحلية، مستندات مرحّلة عبر الـRPC):** لكل 1000 مستند: فاتورة مبيعات نقدية بـ9 سطور ≈ 58,000 صف تدقيق (≈ 36 MB بيانات)، وفاتورة شراء آجلة بـ20 سطراً ≈ 126,000 صف (≈ 96 MB)، وسند قبض بتخصيص تلقائي ≈ 9,000 صف (≈ 9 MB). الصف الواحد ≈ 1 KB مع فهارسه. سنة الشركة الكبيرة (100 ألف فاتورة مبيعات و5 آلاف فاتورة شراء) ≈ 6.4 مليون صف ≈ 6–7 GB، أي أن التدقيق هو الجدول الأكبر في القاعدة.
- **سياسة الاحتفاظ (قرار وثيقة، لا كود):** لا حذف من `audit.log` أبداً (لا مهمة تنظيف ولا `delete`، والجدول بلا صلاحية كتابة لأي دور تطبيقي). بعد الانتقال إلى Supabase Pro: أرشفة سنوية لصفوف السنة المالية المقفلة إلى ملف خارج القاعدة (تصدير ثم تحقق من العدد ثم نقل)، تُنفَّذ بموافقة المالك وفق إجراء تشغيلي يُكتب حينها؛ إلى ذلك الحين يُراقَب حجم الجدول شهرياً مع مراجعة `pg_stat_statements`. قائمة التدقيق `audit_log_list` تقرأ بالفهرس `(company_id, occurred_at desc, id desc)` فلا يتأثر زمنها بحجم الجدول (6.8 مللي ثانية على 1.1 مليون صف).

## 8. الفهارس الإلزامية (فحص في CI)
- كل `company_id` (غالباً كأول عمود في فهرس مركّب).
- كل مفتاح أجنبي.
- `(company_id, status, <date>)` لكل جدول مستندات.
- اختبار pgTAP يفشل إذا وُجد مفتاح أجنبي بلا فهرس (استعلام الكشف المرجعي من إرشادات Supabase).
