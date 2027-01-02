# ميزان — مخطط قاعدة البيانات (ERD)

> المرجع: TRD 01 (الأساس) وTRD 02 (الجداول) وTRD 07 (الالتزامات). التاريخ: 2026-11-25 · الحالة: مسودة للمراجعة.
> المخططات بصيغة Mermaid، وتظهر رسوماً في GitHub وفي أغلب محررات Markdown.

## اصطلاحات تنطبق على كل الجداول (غير مرسومة لتبقى المخططات مقروءة)

- **`company_id uuid not null → companies.id`** في كل جدول أعمال: هو مفتاح العزل في RLS، وأول عمود في الفهارس المركّبة. لا يُرسم سهمه في المخططات 2 إلى 6.
- **المفتاح الأساسي** `id uuid` في كل جدول. فواتير نقطة البيع: `id = client_uuid` الذي أنشأه الجهاز.
- **أعمدة مشتركة**: `created_at`, `created_by`, `updated_at`, `updated_by`.
- **المال** `numeric(20,4)` · **أسعار الصرف** `numeric(20,8)` · **الكميات** `numeric(20,6)` (تظهر في المخططات كـ `numeric`).
- **المراجع متعددة الأشكال** (polymorphic): `journal_entries.source_type/source_id` و`stock_moves.source_type/source_id` و`document_payments.document_type/document_id` تشير إلى المستند المصدر في أي وحدة؛ تُرسم كخط منقط في المخطط 7 فقط.
- **المخططات**: `public` (الجداول + RPC)، `private` (دوال داخلية وعدّادات حد الطلبات)، `audit` (سجل التدقيق).

---

## 1. المنصة والعزل والصلاحيات

```mermaid
erDiagram
    auth_users ||--o| profiles : "ملف المستخدم"
    auth_users ||--o{ company_members : "عضو في"
    auth_users ||--o| platform_admins : "مدير منصة"

    companies ||--o{ branches : "تملك"
    companies ||--o{ company_members : "أعضاء"
    companies ||--o{ company_role_overrides : "تعديل أذونات"
    companies ||--o{ subscription_events : "أحداث الاشتراك"
    companies ||--o{ fiscal_years : "سنوات مالية"
    companies ||--o{ document_sequences : "سلاسل الترقيم"
    companies ||--o{ share_links : "روابط عامة"
    companies ||--o{ import_jobs : "عمليات استيراد"
    companies ||--o{ audit_log : "سجل التدقيق"
    plans ||--o{ subscription_events : "الباقة"

    branches ||--o{ warehouses : "مخازن"
    branches ||--o{ pos_terminals : "أجهزة بيع"
    branches ||--o{ document_sequences : "ترقيم الفرع"
    company_members ||--o{ member_branches : "نطاق الفروع"
    branches ||--o{ member_branches : ""
    roles ||--o{ company_members : "دور"
    roles ||--o{ role_permissions : "أذونات ثابتة"
    roles ||--o{ company_role_overrides : ""
    fiscal_years ||--o{ fiscal_periods : "فترات شهرية"

    companies {
        uuid id PK
        text name
        text activity_type "supermarket / wholesale / other"
        text base_currency "SDG ثابتة"
        text status "trial / active / past_due / read_only / suspended"
        timestamptz trial_ends_at
        timestamptz subscription_ends_at
        int max_branches
        text legal_name "M3: هوية الشركة على المستندات (كلها nullable)"
        text name_en
        text tax_number
        text commercial_registration
        text address
        text city
        text country
        text phone
        text email
        jsonb settings "الوحدات المخفية، التقريب، الطباعة، allow_negative_stock (O37: الافتراضي غير مسموح؛ الشركة الجديدة تُكتب false)، max_discount_pct في settings الفرع، whatsapp_template وscale_barcode وreceipt"
    }
    branches {
        uuid id PK
        uuid company_id FK
        text code UK "فريد داخل الشركة"
        text name_ar
        text name_en
        text phone
        boolean is_active
        jsonb settings
    }
    warehouses {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK
        text code
        text name_ar
        text kind "normal / transit"
        boolean is_default_sales
        boolean is_active
    }
    pos_terminals {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK
        text code UK "مثل KH1"
        text status "pending / active / revoked"
        text device_fingerprint
        uuid approved_by FK
        timestamptz last_sync_at
    }
    company_members {
        uuid id PK
        uuid company_id FK
        uuid user_id FK "auth.users"
        text role FK
        boolean all_branches
        text status "invited / active / suspended"
        text pin_hash "bcrypt (رمز الاعتماد)"
        text pos_pin_hash "رمز البيع المنفصل"
        int pos_pin_failed_count
        timestamptz pos_pin_locked_until
    }
    member_branches {
        uuid member_id PK,FK
        uuid branch_id PK,FK
    }
    roles {
        text code PK "owner, branch_manager, cashier, ..."
        text name_ar
    }
    role_permissions {
        text role_code PK,FK
        text permission PK "sales.invoice.post ..."
    }
    company_role_overrides {
        uuid company_id PK,FK
        text role_code PK,FK
        text permission PK
        boolean granted
    }
    platform_admins {
        uuid user_id PK,FK
    }
    profiles {
        uuid user_id PK,FK
        text full_name
        text phone
        text locale
        uuid last_company_id
    }
    plans {
        text code PK
        int max_branches
        numeric price_monthly
    }
    subscription_events {
        uuid id PK
        uuid company_id FK
        text event "activated / extended / suspended / note"
        text plan_code FK
        date period_start
        date period_end
        text payment_note
    }
    fiscal_years {
        uuid id PK
        uuid company_id FK
        date start_date
        date end_date
        text status
    }
    fiscal_periods {
        uuid id PK
        uuid fiscal_year_id FK
        date start_date
        date end_date
        text status "open / closed"
    }
    document_sequences {
        uuid company_id PK,FK
        uuid branch_id PK,FK
        text doc_type PK
        text prefix
        bigint next_value
    }
    share_links {
        uuid id PK "في مخطط private: private.share_links"
        uuid company_id FK
        text token UK "32 بايت عشوائية (43 حرف base64url)"
        text document_type "sales_invoice / sales_return / customer_receipt / sales_quote"
        uuid document_id
        uuid created_by FK
        timestamptz revoked_at
        uuid revoked_by FK
        timestamptz expires_at
    }
    import_jobs {
        uuid id PK
        uuid company_id FK
        text kind "items (T003 Task 8)"
        text file_name "اختياري، حتى 200 حرف"
        text status "applied (validated / failed محجوزتان)"
        int row_count
        text rows_hash "md5 للصفوف (إعادة الإرسال)"
        uuid client_request_id "request_id (فريد لكل شركة ونوع؛ kind items للاستيراد و price_bulk لتحديث الأسعار الجماعي)"
        jsonb errors
        jsonb result "أعداد فقط، بلا تكلفة"
        uuid created_by
    }
    audit_log {
        bigint id PK "audit.log"
        uuid company_id FK
        timestamptz occurred_at
        uuid user_id
        uuid member_id
        uuid branch_id
        uuid terminal_id
        text action
        text table_name
        uuid record_id
        jsonb old_data
        jsonb new_data
        uuid approved_by
    }
```

---

## 2. الحسابات والعملات

```mermaid
erDiagram
    accounts ||--o{ accounts : "حساب أب"
    accounts ||--o{ account_mappings : "مربوط بعملية"
    branches ||--o{ account_mappings : "تخصيص للفرع"
    accounts ||--o{ journal_lines : "حركات"
    journal_entries ||--|{ journal_lines : "سطور (متوازنة)"
    journal_entries ||--o| journal_entries : "قيد عكسي لـ"
    branches ||--o{ journal_entries : ""
    accounts ||--o{ cash_accounts : "صندوق / بنك"
    branches ||--o{ cash_accounts : ""
    cash_accounts ||--o{ vouchers : "سندات"
    vouchers ||--o{ voucher_allocations : "تخصيص لمستندات"
    accounts ||--o{ taxes : "حسابا الضريبة"
    journal_entries ||--o| opening_import_batches : "قيد دفعة افتتاحية"
    fiscal_years ||--o{ opening_import_batches : "سنة الاستيراد"

    accounts {
        uuid id PK
        uuid company_id FK
        uuid parent_id FK
        text code UK
        text name_ar
        text type "asset / liability / equity / revenue / expense"
        boolean is_group
        text currency "SDG / USD"
        text normal_balance "debit / credit"
        text system_key UK "cash, ar, ap, inventory ..."
        boolean is_control "حساب مراقبة: بلا قيد يدوي ولا رصيد افتتاحي مباشر"
        boolean is_cost_sensitive "لاصق: حساب عليه مفتاح تكلفة؛ قيوده مقيّدة بإذن inventory.cost.view"
        boolean is_active
    }
    account_mappings {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK "null = الشركة"
        text key "sales, cogs, fx_gain, fx_loss, interbranch ... (25 مفتاحاً)"
        uuid account_id FK
    }
    exchange_rates {
        uuid id PK
        uuid company_id FK
        text currency "USD"
        numeric rate "مقابل الجنيه"
        timestamptz effective_at
        uuid entered_by
    }
    journal_entries {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK
        date entry_date
        text number
        text status "draft / posted / reversed"
        text source_type "المستند المصدر"
        uuid source_id
        uuid reversal_of FK
        timestamptz posted_at
        uuid client_request_id "مفتاح إعادة المحاولة للقيد اليدوي (فريد مع الشركة)"
    }
    journal_lines {
        uuid id PK
        uuid entry_id FK
        int line_no
        uuid account_id FK
        uuid branch_id FK
        date entry_date "منسوخ للأداء"
        numeric debit "بالجنيه"
        numeric credit "بالجنيه"
        text currency
        numeric amount_currency
        numeric exchange_rate
        text party_type "customer / supplier / employee"
        uuid party_id
        uuid counterparty_branch_id FK "الفرع المقابل؛ على حساب جاري الفروع 1155 فقط"
    }
    cash_accounts {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK
        uuid account_id FK
        text kind "cash / bank"
        text currency
    }
    vouchers {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK
        text type "receipt / payment / transfer / expense"
        text number
        date voucher_date
        text status
        uuid cash_account_id FK
        text party_type
        uuid party_id
        text currency
        numeric exchange_rate
        numeric amount
        numeric amount_base
        text reference "رقم عملية بنكك"
        text attachment_path
        uuid client_request_id "مفتاح إعادة المحاولة (فريد مع الشركة)"
        text request_hash "md5 للحمولة (سند قبض العميل)"
        jsonb party_snapshot "M7: الطرف كما كان يوم الإصدار؛ null للمسودة؛ لا يتغيّر بعد الترحيل"
        jsonb seller_snapshot "T7-A1: الشركة (البائع) كما كانت يوم الترحيل، لكل سند مرحّل؛ null للمسودة؛ لا يتغيّر بعده"
    }
    voucher_allocations {
        uuid id PK
        uuid voucher_id FK
        text document_type "... / customer_debit (دين مسمّى؛ document_id = سطر قيد)"
        uuid document_id
        numeric amount
        numeric fx_diff_base "فرق العملة المحقق"
    }
    taxes {
        uuid id PK
        uuid company_id FK
        text name_ar
        numeric rate
        boolean is_inclusive
        uuid account_out FK
        uuid account_in FK
        text kind "standard | zero | exempt (T006 M1)"
    }
    opening_import_batches {
        uuid company_id PK
        uuid import_id PK
        int batch_no PK
        int batch_count
        uuid fiscal_year_id FK
        int row_count
        text rows_md5 "لمقارنة إعادة الإرسال"
        uuid entry_id FK
        jsonb result "تُعاد عند التكرار"
        uuid created_by
        timestamptz undone_at "التراجع لا يحذف"
    }
```

---

## 3. الأصناف والمخازن

```mermaid
erDiagram
    item_categories ||--o{ item_categories : "تصنيف أب"
    item_categories ||--o{ items : ""
    units ||--o{ items : "الوحدة الأساسية"
    items ||--|{ item_units : "وحدات"
    units ||--o{ item_units : ""
    item_units ||--o{ item_barcodes : "باركودات"
    price_lists ||--o{ item_prices : ""
    item_units ||--o{ item_prices : "سعر لكل وحدة"
    item_units ||--o{ branch_item_prices : "سعر خاص للفرع"
    items ||--o| item_costs : "التكلفة (محمية)"
    items ||--o{ batches : "تشغيلات"
    items ||--o{ item_warehouse_settings : "حد أدنى لكل مخزن"
    warehouses ||--o{ stock_balances : "أرصدة"
    items ||--o{ stock_balances : ""
    batches ||--o{ stock_balances : ""
    warehouses ||--o{ stock_moves : "حركات"
    items ||--o{ stock_moves : ""
    batches ||--o{ stock_moves : ""
    stock_moves ||--|| stock_move_costs : "التكلفة (محمية)"
    stock_openings ||--o{ stock_moves : "حركات الافتتاح (source_id)"
    stock_transfers ||--|{ stock_transfer_lines : ""
    stock_transfer_lines ||--o| stock_transfer_line_costs : "X"
    warehouses ||--o{ stock_transfers : "من / إلى"
    stock_counts ||--|{ stock_count_lines : ""
    stock_counts ||--o{ stock_count_record_requests : "سجل التكرار"
    stock_counts ||--o{ stock_count_open_items : "أصناف الجرد المفتوح"
    warehouses ||--o{ stock_counts : ""
    stock_adjustments ||--|{ stock_adjustment_lines : ""
    stock_adjustment_lines ||--o| stock_adjustment_line_costs : "تكلفة السطر"
    stock_adjustments ||--o| stock_adjustments : "العكس"
    warehouses ||--o{ stock_adjustments : ""

    items {
        uuid id PK
        uuid company_id FK
        text code UK "فريد بلا اعتبار لحالة الأحرف"
        text name_ar "فهرس pg_trgm"
        text name_en
        uuid category_id FK
        text kind "stock / service"
        uuid base_unit_id FK
        text price_currency "SDG ثابت / USD مربوط"
        uuid tax_id FK
        boolean track_batches
        boolean is_weighed
        text scale_code UK "رمز الميزان"
        int expiry_alert_days
        numeric min_stock
        boolean is_active
    }
    item_categories {
        uuid id PK
        uuid company_id FK
        uuid parent_id FK
        text name_ar
        text name_en
        boolean is_active
    }
    units {
        uuid id PK
        uuid company_id FK
        text name_ar "حبة، كرتونة، كيلو"
        text name_en
        boolean is_active
    }
    item_units {
        uuid id PK
        uuid item_id FK
        uuid unit_id FK
        numeric factor "عدد الوحدات الأساسية"
    }
    item_barcodes {
        uuid id PK
        uuid item_id FK
        uuid item_unit_id FK
        text barcode UK "فريد داخل الشركة"
    }
    price_lists {
        uuid id PK
        uuid company_id FK
        text name_ar "قطاعي، جملة، نصف جملة"
        text name_en
        boolean is_default "واحدة لكل شركة"
        boolean is_active
    }
    item_prices {
        uuid id PK
        uuid price_list_id FK
        uuid item_id FK
        uuid item_unit_id FK
        numeric price "بعملة الصنف"
    }
    branch_item_prices {
        uuid id PK
        uuid branch_id FK
        uuid price_list_id FK
        uuid item_unit_id FK
        numeric price
    }
    item_costs {
        uuid item_id PK,FK
        numeric avg_cost_base "المتوسط المرجّح بالجنيه (10 خانات)"
        numeric last_cost_base
        numeric stock_value_base "قيمة المخزون الدقيقة للصنف (خانتان)"
    }
    item_warehouse_settings {
        uuid item_id PK,FK
        uuid warehouse_id PK,FK
        numeric min_stock
    }
    batches {
        uuid id PK
        uuid item_id FK
        text batch_no UK
        date expiry_date
        date production_date
    }
    stock_balances {
        uuid id PK
        uuid warehouse_id FK
        uuid item_id FK
        uuid batch_id FK "null للأصناف غير المتتبعة"
        numeric qty "بالوحدة الأساسية، قد تكون سالبة"
    }
    stock_moves {
        uuid id PK
        uuid branch_id FK
        uuid warehouse_id FK
        uuid item_id FK
        uuid batch_id FK
        timestamptz move_date
        numeric qty "+ وارد / - صادر"
        text move_type
        text source_type
        uuid source_id
        uuid source_line_id
    }
    stock_move_costs {
        uuid move_id PK,FK
        numeric unit_cost_base "محمي: inventory.cost.view"
        numeric cost_amount "ما يرحّله المستند إلى المخزون: + مدين / - دائن"
        numeric cost_diff_amount "قيد فرق التكلفة: + مدين cogs"
        numeric rounding_amount "قيد التقريب عند نفاد الصنف (Task EN): + مدين rounding / دائن inventory"
        numeric avg_cost_before "متوسط الصنف قبل الحركة (محمي)"
        numeric last_cost_before "آخر تكلفة قبل الحركة (محمي)"
        uuid journal_entry_id FK
        numeric neg_qty "N-4: ما نزل تحت الصفر (خارجة)"
        numeric covered_qty "N-4: ما سدّته من عجز (داخلة)"
        uuid reverses_move_id FK "N-4: الخارجة التي تعكسها"
    }
    stock_openings {
        uuid id PK
        uuid company_id FK
        text status "posted | undone"
        date entry_date
        int row_count
        text rows_hash "بصمة الصفوف بتكلفتها"
        uuid_array branch_ids
        uuid journal_entry_id FK
        uuid undo_entry_id FK
        text undone_reason
    }
    stock_transfers {
        uuid id PK
        text number
        uuid source_warehouse_id FK
        uuid dest_warehouse_id FK
        uuid source_branch_id FK
        uuid dest_branch_id FK
        text status "draft / sent / received / cancelled"
        boolean auto_receive "نفس الفرع: الإرسال يستلم فوراً"
        uuid shortage_approved_by FK
    }
    stock_transfer_lines {
        uuid id PK
        uuid transfer_id FK
        int line_no
        uuid item_id FK
        uuid unit_id FK
        uuid batch_id FK
        numeric qty
        numeric base_qty
        numeric qty_received
    }
    stock_transfer_line_costs {
        uuid id PK
        uuid line_id FK
        numeric cost_amount "X محمي"
    }
    stock_counts {
        uuid id PK
        uuid warehouse_id FK
        uuid branch_id FK
        text number
        jsonb scope "all / category / items"
        text status "in_progress / submitted / posted / cancelled"
        timestamptz started_at
    }
    stock_count_lines {
        uuid id PK
        uuid count_id FK
        uuid item_id FK
        uuid batch_id FK
        numeric book_qty_at_start
        numeric counted_qty "null = لم يُعدّ"
        numeric moves_after_qty
        numeric diff_qty
    }
    stock_count_record_requests {
        uuid id PK
        uuid count_id FK
        uuid request_id
    }
    stock_count_open_items {
        uuid warehouse_id PK
        uuid item_id PK
        uuid count_id FK
    }
    stock_adjustments {
        uuid id PK
        uuid warehouse_id FK
        uuid branch_id FK
        uuid reverses_id FK "للعكس"
        uuid reversed_by_id FK
        text number
        text kind "write_off / reversal"
        text reason "expired / damaged / lost / other"
        text status "draft / posted / cancelled / reversed"
        uuid_array makers
    }
    stock_adjustment_line_costs {
        uuid id PK
        uuid adjustment_id FK
        uuid line_id FK
        numeric cost_amount "inventory.cost.view"
    }
    stock_adjustment_lines {
        uuid id PK
        uuid adjustment_id FK
        uuid item_id FK
        uuid batch_id FK
        uuid unit_id FK
        numeric qty
        numeric base_qty
        text reason
    }
```

---

## 4. المبيعات ونقطة البيع

```mermaid
erDiagram
    price_lists ||--o{ customers : "قائمة افتراضية"
    customers ||--o{ customer_branches : "فروع مسموحة"
    branches ||--o{ customer_branches : ""
    customers ||--o{ sales_quotes : ""
    sales_quotes ||--|{ sales_quote_lines : ""
    customers ||--o{ sales_invoices : ""
    branches ||--o{ sales_invoices : ""
    warehouses ||--o{ sales_invoices : ""
    sales_invoices ||--|{ sales_invoice_lines : ""
    sales_invoice_lines ||--o{ sales_invoice_line_batches : "توزيع FEFO"
    batches ||--o{ sales_invoice_line_batches : ""
    sales_invoices ||--o{ sales_returns : "مرتجع من"
    sales_returns ||--|{ sales_return_lines : ""
    sales_invoice_lines ||--o{ sales_return_lines : "السطر الأصلي"
    pos_terminals ||--o{ pos_shifts : "ورديات"
    company_members ||--o{ pos_shifts : "الكاشير"
    pos_shifts ||--o{ sales_invoices : "فواتير الوردية"
    pos_shifts ||--o{ pos_cash_movements : "حركات الدرج"
    pos_terminals ||--o{ sync_batches : "دفعات مزامنة"
    pos_terminals ||--o{ sync_issues : "مشاكل مزامنة"
    sync_batches ||--o{ sync_issues : ""
    pos_shifts ||--o{ pos_shift_refund_claims : "مردودات نقدية"
    sales_returns ||--o{ pos_shift_refund_claims : ""
    company_members ||--o{ sales_invoices : "الكاشير"
    customers ||--o{ customer_openings : "رصيد افتتاحي"
    customer_openings ||--|{ customer_opening_lines : "سطور بتواريخ استحقاق"
    journal_entries ||--o| customer_openings : "قيد الافتتاح"
    branches ||--o{ pos_quick_buttons : ""
    item_units ||--o{ pos_quick_buttons : ""

    customers {
        uuid id PK
        uuid company_id FK
        text code UK
        text name "فهرس pg_trgm"
        text phone "واتساب"
        uuid price_list_id FK
        text currency "SDG / USD"
        numeric credit_limit
        int payment_terms_days
        boolean all_branches
        boolean is_cash_customer "عميل نقدي واحد لكل شركة"
        boolean is_active
        text customer_type "M5: individual / company (النقدي فرد دائماً)"
        text tax_number "M5: كما كُتب بأرقام لاتينية؛ التكرار تنبيه لا رفض"
        text commercial_registration "M5"
        text national_id "M5: لا يُقرأ من الجدول (صلاحية أعمدة)؛ customer_national_id"
        text contact_name "M5"
        text email "M5"
    }
    customer_openings {
        uuid id PK
        uuid company_id FK
        uuid customer_id FK
        uuid branch_id FK
        text status "posted / undone (واحد حيّ لكل عميل)"
        date entry_date
        text currency "SDG / USD"
        numeric amount "بعملة العميل"
        numeric exchange_rate
        numeric amount_base "سطر 3214 بالجنيه"
        int line_count "1..200"
        uuid journal_entry_id FK
        uuid client_request_id "إلزامي، فريد لكل شركة"
        text request_hash
        timestamptz undone_at
        uuid undone_by
        text undone_reason
        uuid undo_entry_id FK
    }
    customer_opening_lines {
        uuid opening_id PK,FK
        int line_no PK "= رقم سطر القيد"
        numeric amount
        date due_date "null = تاريخ الافتتاح + شروط العميل"
        text reference
    }
    customer_branches {
        uuid customer_id PK,FK
        uuid branch_id PK,FK
    }
    sales_quotes {
        uuid id PK
        uuid branch_id FK
        uuid customer_id FK
        text number
        date quote_date
        date valid_until
        uuid price_list_id FK
        numeric price_rate "سعر الدولار الذي حُلّت به أسعار القائمة المحوَّلة عند الحفظ"
        text status
        jsonb party_snapshot "M7: العميل كما كان حين خرج العرض من المسودة؛ null للمسودة؛ يُعاد كتابته إن تغيّر العميل والعرض صادر قابل للتعديل ويُمسح بعودته إلى المسودة؛ لا يتغيّر بعد التحويل"
        jsonb seller_snapshot "T7-A1: الشركة (البائع) كما كانت حين خرج العرض من المسودة؛ null للمسودة ويُمسح بعودته إليها؛ لا يتغيّر بعد التحويل"
    }
    sales_quote_lines {
        uuid id PK
        uuid quote_id FK
        uuid item_unit_id FK
        numeric qty
        numeric unit_price
        numeric list_price
    }
    sales_invoices {
        uuid id PK "= client_uuid الجهاز لفواتير نقطة البيع"
        uuid company_id FK
        uuid branch_id FK
        uuid warehouse_id FK
        text number
        date invoice_date
        uuid customer_id FK
        uuid price_list_id FK
        text currency
        numeric price_rate "سعر الدولار الذي حُلّت به أسعار القائمة المحوَّلة عند الحفظ"
        numeric exchange_rate
        date due_date
        numeric invoice_discount
        numeric total
        numeric total_base
        numeric paid_amount
        numeric balance_due
        numeric change_amount "الباقي بالجنيه مقابل دفعة دولار"
        text status "draft / posted / cancelled"
        text origin "backoffice / pos"
        uuid quote_id FK "فاتورة واحدة لكل عرض"
        jsonb draft_payments "للمسودة فقط"
        uuid approved_by FK "من وافق على خصم أو ائتمان"
        uuid journal_entry_id FK
        uuid cogs_entry_id FK "قيد التكلفة"
        uuid reversal_entry_id FK
        uuid cogs_reversal_entry_id FK
        uuid terminal_id FK
        uuid shift_id FK
        uuid cashier_member_id FK
        timestamptz client_created_at
        uuid pos_shift_client_uuid "وردية الجهاز حتى تصل"
        jsonb party_snapshot "M7: الطرف كما كان يوم الإصدار؛ null للمسودة؛ لا يتغيّر بعد الترحيل"
        jsonb seller_snapshot "T7-A1: الشركة (البائع) كما كانت يوم الترحيل (فاتورة نقطة البيع: يوم الرفع)؛ null للمسودة؛ لا يتغيّر بعده"
    }
    sales_invoice_lines {
        uuid id PK
        uuid invoice_id FK
        int line_no
        uuid item_id FK
        uuid item_unit_id FK
        numeric qty
        numeric unit_price
        numeric list_price "سعر القائمة المحلول عند الحفظ (null = لا سعر)"
        numeric discount
        numeric header_discount "حصة خصم الفاتورة"
        uuid tax_id FK
        numeric tax_amount
        numeric line_total
        numeric base_qty
        uuid batch_id FK "التشغيلة التي سمّاها المستخدم"
        boolean weight_from_barcode
    }
    sales_invoice_line_batches {
        uuid line_id PK,FK
        uuid batch_id PK,FK
        numeric base_qty
    }
    sales_returns {
        uuid id PK
        uuid branch_id FK
        uuid warehouse_id FK "مخزن العودة"
        uuid original_invoice_id FK "null = بلا فاتورة ومعتمد"
        uuid customer_id FK
        uuid journal_entry_id FK "قيد الإيراد (قيد التكلفة منفصل بالمصدر)"
        text number "RET"
        date return_date
        numeric total
        numeric cash_refund
        numeric balance_credit "cash_refund + balance_credit = total"
        text status "posted فقط"
        uuid client_request_id "إلزامي، فريد لكل شركة"
        uuid approved_by FK
        jsonb party_snapshot "M7: العميل كما كان يوم المرتجع (يُكتب عند إدراجه، والمرتجع لا يكون مسودة)؛ لا يتغيّر بعده"
        jsonb seller_snapshot "T7-A1: الشركة (البائع) كما كانت يوم المرتجع (عند إدراجه)؛ لا يتغيّر بعده"
    }
    sales_return_lines {
        uuid id PK
        uuid return_id FK
        uuid original_line_id FK "null بلا فاتورة"
        uuid item_id FK
        uuid batch_id FK "التي سمّاها المستخدم فقط؛ دفعات العودة من stock_moves"
        numeric qty
        numeric discount_net "أساس الطرف 4122"
        numeric line_total "net + tax_amount"
    }
    pos_shifts {
        uuid id PK "= client_uuid الجهاز"
        uuid branch_id FK
        uuid terminal_id FK "وردية مفتوحة واحدة لكل جهاز"
        uuid cash_account_id FK "درج الفرع"
        uuid cashier_member_id FK
        text status "open / closed"
        timestamptz opened_at
        timestamptz closed_at
        uuid closed_by_member_id FK
        numeric opening_cash
        numeric expected_cash
        numeric device_expected_cash
        numeric counted_cash
        numeric refund_cash "مردودات نقدية في النافذة"
        numeric late_cash "مبيعات رُحّلت بعد الإغلاق"
        uuid over_short_entry_id FK
    }
    pos_cash_movements {
        uuid id PK "= client_uuid الجهاز"
        uuid terminal_id FK
        uuid shift_id FK "null حتى تصل الوردية"
        uuid shift_client_uuid
        text kind "in / out"
        numeric amount
        text reason
        uuid member_id FK
        uuid counter_account_id FK "حساب مصروف أو صندوق آخر"
        uuid journal_entry_id FK
        timestamptz client_created_at
    }
    pos_shift_refund_claims {
        uuid payment_id PK,FK "document_payments"
        uuid shift_id FK
        uuid return_id FK
        numeric amount
    }
    pos_quick_buttons {
        uuid id PK
        uuid branch_id FK "null = كل الفروع"
        uuid item_id FK
        uuid item_unit_id FK
        int position "0..999"
        text label
    }
    sync_batches {
        uuid id PK
        uuid terminal_id FK
        uuid member_id FK
        timestamptz received_at
        int documents
        int posted
        int duplicates
        int rejected
    }
    sync_issues {
        uuid id PK
        uuid terminal_id FK
        uuid batch_id FK
        uuid client_uuid
        text doc_type "invoice / shift / cash_movement / shift_close"
        text kind "rejected / review"
        text status "open / resolved / discarded"
        text error_code
        jsonb error_detail
        jsonb payload "آخر نسخة"
        jsonb device_payload "ما أرسله الجهاز"
        uuid uploader_member_id FK
        uuid invoice_id FK
        text resolution "retry / discard / attached / reviewed / superseded"
        text resolution_note
        uuid resolved_by_member_id FK
    }
```

---

## 5. المشتريات

```mermaid
erDiagram
    suppliers ||--o{ purchase_orders : ""
    suppliers ||--o| supplier_bank : "البيانات البنكية"
    purchase_orders ||--|{ purchase_order_lines : ""
    suppliers ||--o{ purchase_invoices : ""
    branches ||--o{ purchase_invoices : ""
    warehouses ||--o{ purchase_invoices : "المخزن المستلم"
    purchase_invoices ||--|{ purchase_invoice_lines : ""
    purchase_invoices ||--o{ purchase_invoice_extra_costs : "نقل، تخليص"
    accounts ||--o{ purchase_invoice_extra_costs : ""
    purchase_invoices ||--o{ purchase_returns : "مرتجع من"
    purchase_returns ||--|{ purchase_return_lines : ""
    batches ||--o{ purchase_return_lines : "التشغيلة المرتجعة"

    suppliers {
        uuid id PK
        uuid company_id FK
        text code UK
        text name
        text phone "واتساب"
        text currency "SDG / USD"
        int payment_terms_days
        text tax_number "M6"
        text commercial_registration "M6"
        text contact_name "M6"
        text email "M6"
        boolean is_active
    }
    supplier_bank {
        uuid id PK "محمي: purchases.suppliers.manage أو purchases.payment.post"
        uuid supplier_id FK "UK"
        text bank_name
        text bank_account_no "الحساب المحلي / بنكك"
        text iban "آيبان بخانات تحقق"
        timestamptz bank_changed_at "يضعه trigger عند التغيير فقط"
        uuid bank_changed_by
        boolean bank_first_entry "أول إدخال لا تغيير (trigger)"
    }
    purchase_orders {
        uuid id PK
        uuid branch_id FK
        uuid supplier_id FK
        text number
        date order_date
        text currency
        text status
        jsonb party_snapshot "M7: المورد كما كان حين خرج الأمر من المسودة؛ null للمسودة وللأمر الملغى من المسودة؛ يُعاد كتابته إن تغيّر المورد والأمر مُرسَل قابل للتعديل ويُمسح بعودته إلى المسودة؛ لا يتغيّر منذ أول استلام أو الإقفال أو الإلغاء"
        jsonb seller_snapshot "T7-A1: الشركة كما كانت حين خرج الأمر من المسودة؛ null للمسودة وللملغى من المسودة ويُمسح بعودته إليها؛ لا يتغيّر منذ أول استلام أو الإقفال أو الإلغاء"
    }
    purchase_order_lines {
        uuid id PK
        uuid order_id FK
        uuid item_unit_id FK
        numeric qty
        numeric unit_cost
    }
    purchase_invoices {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK
        uuid warehouse_id FK
        text number
        text supplier_invoice_no
        date invoice_date
        date due_date "الاستحقاق (M2)"
        uuid supplier_id FK
        text currency
        numeric exchange_rate "سعر الصفقة"
        numeric extra_costs_total
        numeric total
        numeric total_base
        numeric balance_due
        text status
        jsonb party_snapshot "M7: الطرف كما كان يوم الإصدار؛ null للمسودة؛ لا يتغيّر بعد الترحيل"
    }
    purchase_invoice_lines {
        uuid id PK
        uuid invoice_id FK
        uuid item_id FK
        uuid warehouse_id FK "T013: فارغ = مخزن الفاتورة"
        uuid item_unit_id FK
        numeric qty
        numeric unit_cost
        numeric discount
        uuid tax_id FK
        text batch_no "إلزامي للمتتبعة"
        date expiry_date
        numeric allocated_extra_cost_base
        numeric line_total
    }
    purchase_invoice_extra_costs {
        uuid id PK
        uuid invoice_id FK
        text description
        numeric amount
        uuid account_id FK
    }
    purchase_returns {
        uuid id PK
        uuid branch_id FK
        uuid original_invoice_id FK
        text number
        text status
        jsonb party_snapshot "M7: المورد كما كان يوم المرتجع (يُكتب عند إدراجه، والمرتجع لا يكون مسودة)؛ لا يتغيّر بعده"
    }
    purchase_return_lines {
        uuid id PK
        uuid return_id FK
        uuid item_id FK
        uuid batch_id FK
        numeric qty
    }
```

---

### 5.1 ما بنته T005 فعلاً (تحديث T005 Task 14)

الجداول كما أنشأتها الـmigrations (المرجع هو الملف، لا المخطط أعلاه). كلها `company_id` مع RLS مفروض، بلا سياسة كتابة ولا سياسة `anon`، والكتابة عبر RPC فقط (TRD 03 §8):

| الـmigration | الجداول | ملاحظات |
|---|---|---|
| `20270120000002` | `suppliers`, `supplier_openings`, `supplier_opening_lines` | الرصيد الافتتاحي مستند مستقل له سطور (مستحق في تاريخه + مدة السداد)، لا عمود على المورد |
| `20270120000003` | `purchase_orders`, `purchase_order_lines` | نوع مشاركة جديد `purchase_order` في `private.share_links` |
| `20270120000004` | `purchase_invoices`, `purchase_invoice_lines`, `purchase_invoice_extra_costs` | السداد في `document_payments` القائم (`document_type = 'purchase_invoice'`) |
| `20270120000005` | `purchase_returns`, `purchase_return_lines` | الرصيد الدائن في `document_payments` (`purchase_return`) |
| `20270120000006` | — | أعمدة: `vouchers.discount_amount` (خصم مكتسب، سند صرف لمورد فقط)، `private.settlement_sources.voucher_type`؛ علاقات التسوية `private.settlement_purchase_invoices` و`settlement_purchase_returns` |
| `20270121000002` | — | عمود `purchase_invoices.due_date` (M2): يُخزَّن عند الاعتماد (المُختار، وإلا التاريخ + مدة سداد المورد)، ويبقى فارغاً لمورد بلا مدة سداد كما في فواتير المبيعات (تُعدّ مستحقة في تاريخها كما قبل M2)، ومسودة بلا قيمة = تلقائي؛ أعمار الدائنين تقرأ `coalesce(due_date, invoice_date + مدة المورد)` كما في جانب العملاء، فلا يحرّك تغييرُ مدة المورد فاتورةً لها تاريخ مخزَّن |
| `20270121000006` | `supplier_bank` | مهمة الحقول الناقصة M6: أعمدة `suppliers.tax_number`, `commercial_registration`, `contact_name`, `email` (تُقرأ مع المورد)؛ البيانات البنكية في جدول مستقل (لا أعمدة في `suppliers` التي يقرؤها مدير الفرع) يُقرأ بـ`purchases.suppliers.manage` أو `purchases.payment.post` فقط ويُكتب بـ`supplier_upsert`؛ `bank_changed_at`/`bank_changed_by` يضعهما trigger عند تغيّر قيمة بنكية فعلاً، و`bank_first_entry` يميّز أول إدخال (إدراج الصف) عن التغيير؛ الرقم الضريبي والسجل التجاري المكرران تحذير لا رفض (فهرسان على مفتاح الرقم المطبَّع) |
| `20270130000001` | `receipt_notes`, `receipt_note_lines` | إذن استلام مرقّم لكل فاتورة ومخزن (T013)، ومعه العمود `purchase_invoice_lines.warehouse_id` (فارغ = مخزن الفاتورة) |
| `20270131000001` | `purchase_line_receipts`, `purchase_line_costs`, `purchase_invoice_receipts`, `receipt_note_line_costs` | الاستلام اللاحق (T013): الكميات والمال في جدولين، وحالة الفاتورة؛ ومعه الأعمدة `purchase_invoices.receipt_mode`, `expected_arrival_date`, `transit_account_id` و`purchase_order_lines.in_transit_qty`، والحساب 1144 |
| `20270202000001` | `purchase_claims`, `purchase_claim_lines`, `purchase_claim_settlements`, `purchase_cost_spreads`, `item_value_shifts` | المطالبات على الموردين (T013) وأثر كل مبلغ وُزّع على ما وصل؛ ومعه أعمدة `purchase_returns.claim_settlement_id`, `freight_amount` وأعمدة إلغائه، والحساب 1156. ومصدر `receipt_note` في `item_value_shifts` منذ `20270206000002` (5أ)، وتقرؤه ربحية الأصناف منذ `20270207000003` (5ب، بلا جدول جديد) |
| `20270203000003` | `private.expense_distributions`, `private.expense_distribution_sources`, `private.expense_distribution_shares` | المصاريف الموزعة على شحنة (T013، الجزء 4أ)، لا تُقرأ إلا بدوالها؛ ومعها أعمدة الاستيراد في `purchase_invoices` (`20270203000001`) و`accounts.import_basis` (`20270203000002`) |
| `20270205000001` | `purchase_expenses` | فواتير مصاريف الاستيراد على الموردين (T013، الجزء 4ب)، تُقرأ بقاعدة فواتير المشتريات وتُكتب بدالتيها؛ ومعها `accounts.import_customs` |

## 6. الموارد البشرية والرواتب

```mermaid
erDiagram
    branches ||--o{ employees : ""
    departments ||--o{ employees : ""
    company_members |o--o| employees : "الكاشير موظف أيضاً"
    employees ||--o{ employee_salary : "تاريخ الراتب"
    employees ||--o| employee_identity : "الهوية"
    employees ||--o{ employee_components : "بدلات وخصومات"
    pay_components ||--o{ employee_components : ""
    accounts ||--o{ pay_components : "الحساب المرتبط"
    employees ||--o{ attendance_days : "حضور"
    leave_types ||--o{ attendance_days : ""
    employees ||--o{ leave_balances : ""
    leave_types ||--o{ leave_balances : ""
    employees ||--o{ employee_advances : "سلف"
    employee_advances ||--|{ advance_installments : "أقساط"
    vouchers ||--o| employee_advances : "سند الصرف"
    payroll_runs ||--|{ payroll_lines : ""
    employees ||--o{ payroll_lines : ""
    payroll_lines ||--o{ payroll_adjustments : "مكافأة، جزاء"
    payroll_lines ||--o{ advance_installments : "قسط مخصوم"

    employees {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK
        uuid department_id FK
        text code UK
        text full_name
        text phone
        text job_title
        date hire_date
        date end_date
        text status
        text pay_method "cash / bank"
        uuid member_id FK
    }
    departments {
        uuid id PK
        uuid company_id FK
        text name_ar
    }
    employee_identity {
        uuid id PK "محمي: hr.employees.manage وفرع الموظف"
        uuid employee_id FK "UK"
        text id_type "national_id / passport / residence"
        text id_number "UK مع النوع (والجواز مع الجنسية)"
        date id_expiry
        text nationality
        date date_of_birth
        text gender "male / female"
        text social_insurance_no "UK"
    }
    employee_salary {
        uuid id PK "محمي: hr.payroll.view"
        uuid employee_id FK
        date effective_from
        numeric basic
        text currency
    }
    pay_components {
        uuid id PK
        uuid company_id FK
        text code
        text kind "allowance / deduction / employer_contribution"
        text calc "fixed / percent_of_basic"
        numeric default_value
        uuid account_id FK
        uuid liability_account_id FK
    }
    employee_components {
        uuid id PK
        uuid employee_id FK
        uuid component_id FK
        numeric value
        date effective_from
        date effective_to
    }
    attendance_days {
        uuid id PK
        uuid employee_id FK
        date day UK "مع employee_id"
        text status "present / absent / leave / late / off"
        int late_minutes
        numeric overtime_hours
        uuid leave_type_id FK
        text source "manual / import"
    }
    leave_types {
        uuid id PK
        uuid company_id FK
        text name_ar
        boolean is_paid
        int annual_days
    }
    leave_balances {
        uuid id PK
        uuid employee_id FK
        uuid leave_type_id FK
        int year
        numeric entitled
        numeric used
    }
    employee_advances {
        uuid id PK
        uuid employee_id FK
        text number
        numeric amount
        numeric installment_amount
        date start_month
        text status
        uuid voucher_id FK
    }
    advance_installments {
        uuid id PK
        uuid advance_id FK
        date month
        numeric amount
        text status "scheduled / deducted / postponed"
        uuid payroll_line_id FK
    }
    payroll_runs {
        uuid id PK
        uuid company_id FK
        uuid branch_id FK "null = كل الفروع"
        date month
        text number
        text status "draft / approved / paid / cancelled"
        numeric exchange_rate
        uuid approved_by
        jsonb seller_snapshot "T7-A1: الشركة كما كانت يوم الاعتماد، بائع كل قسيمة من المسير؛ null للمسودة؛ لا يتغيّر بعده"
    }
    payroll_lines {
        uuid id PK
        uuid run_id FK
        uuid employee_id FK
        uuid branch_id FK
        numeric basic
        numeric allowances
        numeric deductions
        numeric absence_deduction
        numeric advance_deduction
        numeric overtime
        numeric net
    }
    payroll_adjustments {
        uuid id PK
        uuid line_id FK
        numeric amount
        text reason
    }
```

`hr_settings` (سطر واحد لكل شركة: `absence_divisor`, `late_rule`, `overtime_rate`) غير مرسوم.

---

### 6.1 ما بنته T005 فعلاً (تحديث T005 Task 14)

| الـmigration | الجداول | ملاحظات |
|---|---|---|
| `20270120000007` | `departments`, `employees`, `employee_salary`, `pay_components`, `employee_components`, `hr_settings`, `leave_types`, `leave_balances`, `attendance_days`, `employee_advances`, `advance_installments` | `hr_settings` صف لكل شركة (الإجازة السنوية، معدل الإضافي، قاعدة التأخير، مقسوم الغياب)؛ الحضور بالاستثناءات فقط (لا صف = حاضر) |
| `20270120000008` | `payroll_runs`, `payroll_lines`, `payroll_adjustments`, `payroll_payments`, `payroll_payment_lines` | المسير من نوعين (`regular` و`correction`)؛ الصرف دفعات مستقلة لها سندات؛ السلفة الناتجة عن زيادة صرف بلا سند (`payroll_line_id`, `entry_id`) |
| `20270120000009`, `000010` | — | نوع مشاركة `payslip`؛ حجب سندات الرواتب والسلف في الصندوق عمّن لا يملك صلاحيتها |
| `20270121000004` | `employee_identity` | مهمة الحقول الناقصة M4: هوية الموظف في جدول مستقل (لا أعمدة في `employees` التي يقرؤها مدير الفرع)؛ تُقرأ بـ`hr.employees.manage` وفرع الموظف فقط، وتُكتب بـ`employee_identity_set`. رقم الوثيقة ورقم التأمين فريدان في الشركة كلها، فلا يُجاب من لا يغطي كل الفروع بما يكشف أرقام فروع لا يقرؤها: الاستيراد يرفض له العمودين (`out_of_scope`)، و`employee_identity_set` تجيبه بالتصادم دون رفع وتحسبه، وبعد 10 في الساعة يُرفض له تغيير أي رقم (`RATE_LIMITED`). خطر متبقٍّ مقبول (القرار H في رأس الـmigration): يعرف هذا العضو، رقماً واحداً في كل طلب، هل الرقم مسجّل في الشركة — 10 إجابات «مسجّل» في الساعة على الأكثر، أما «غير مسجّل» فكتابة حقيقية للرقم عند موظف من فرعه تُسجَّل في التدقيق ولا يحدّها إلا حدّ الطلبات العام للمستخدم؛ ولا يُذكر أبداً أي موظف أو فرع يحمل الرقم |

المنصة (§1) في T005: `public.subscription_requests`, `public.company_credit_movements`, `private.payment_methods`, `private.platform_settings`، وأعمدة أسعار جديدة في `plans` و`subscription_events.request_id` (`20270120000011`)؛ حاوية `subscription-receipts`.

## 7. الصورة الكاملة: كيف تترابط الوحدات

كل مستند مرحّل في أي وحدة يُنتج **قيداً** في الحسابات، والمستندات التي تحرّك البضاعة تُنتج **حركات مخزون**. الخطوط المنقطة مراجع متعددة الأشكال (`source_type` + `source_id`).

```mermaid
erDiagram
    companies ||--o{ branches : ""
    companies ||--o{ company_members : ""
    branches ||--o{ warehouses : ""
    branches ||--o{ pos_terminals : ""

    sales_invoices }o..|| journal_entries : "قيد البيع"
    sales_returns }o..|| journal_entries : "قيد المرتجع"
    purchase_invoices }o..|| journal_entries : "قيد الشراء"
    vouchers }o..|| journal_entries : "قيد السند"
    payroll_runs }o..|| journal_entries : "قيد الرواتب"
    stock_adjustments }o..|| journal_entries : "قيد الإتلاف"

    sales_invoices ||..o{ stock_moves : "صادر"
    sales_returns ||..o{ stock_moves : "وارد"
    purchase_invoices ||..o{ stock_moves : "وارد"
    purchase_returns ||..o{ stock_moves : "صادر"
    stock_transfers ||..o{ stock_moves : "صادر ثم وارد"
    stock_counts ||..o{ stock_moves : "تسوية"
    stock_adjustments ||..o{ stock_moves : "إتلاف"

    sales_invoices ||..o{ document_payments : "طرق الدفع"
    sales_returns ||..o{ document_payments : "طرق الاسترداد (document_type = sales_return)"
    purchase_invoices ||..o{ document_payments : "طرق الدفع"
    cash_accounts ||--o{ document_payments : "الصندوق / البنك"

    journal_entries ||--|{ journal_lines : ""
    stock_moves }o--|| stock_balances : "تحدّث الرصيد"

    document_payments {
        uuid id PK
        uuid company_id FK
        text document_type
        uuid document_id
        int line_no
        text method "cash / bank / credit / cash_usd"
        uuid cash_account_id FK
        text currency
        numeric amount
        numeric rate
        numeric amount_base
        numeric change_amount "الباقي (cash_usd)"
        text reference
        text attachment_path
    }
```

---

## 8. خارج المخطط العام: مخطط `private`

| الجدول | الغرض | المرجع |
|---|---|---|
| `private.rate_hits` (unlogged) | سجل طلبات بنافذة منزلقة لحد الطلبات | TRD 07 §1.2 |
| `private.rate_limit_rules` | الحدود القابلة للضبط | TRD 07 §1.3 |

## 9. ثوابت تتحقق منها الاختبارات (TRD 06 §2)

1. لكل `journal_entries`: مجموع `debit` = مجموع `credit` في سطورها.
2. لكل (مخزن، صنف، تشغيلة): `stock_balances.qty` = مجموع `stock_moves.qty`.
3. (T012) رصيد `inventory` ناقص الدائن في `inventory_undelivered` (1143، بضاعة بيعت ولم تُسلَّم) في القيود المرحّلة، وهو رصيد `inventory` وحده حين لا حجز، = مجموع `item_costs.stock_value_base` **بالتمام** (حين يرحّل كل مستند `cost_amount` الذي أعاده المحرك، والبضاعة في الطريق بينها: إرسالها مدين `goods_in_transit` / دائن `inventory` والاستلام عكسه، ورصيد `goods_in_transit` = مجموع المبالغ المفتوحة ويعود صفراً تاماً)، و`stock_value_base` تساوي `Q × avg_cost_base` بفارق ≤ 0.01 لكل صنف Q ≥ 0 وحجمه < 10⁸ (Q = كمية المخازن العادية، لا الانتقالي)، وتساوي 0 حين Q = 0.
4. رصيد كل عميل/مورد في `journal_lines` (حسب `party_id`) = كشف حسابه.
5. لكل مستند مرحّل: قيد واحد فقط (`unique(company_id, source_type, source_id)` على القيود المرحّلة).
6. لكل فاتورة جهاز: `client_uuid` لا يتكرر (`unique(company_id, client_uuid)`).
