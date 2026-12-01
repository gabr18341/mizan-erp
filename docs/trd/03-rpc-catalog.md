# TRD 03 — فهرس دوال RPC

> كل الدوال في `public`، `security definer`، `search_path = ''`، تعيد `jsonb`، وأول معامل `p_company_id uuid`. النمط في TRD 01 §6.
> الأسماء: `<module>_<entity>_<action>`. التوقيع لا يتغير بعد النشر.

## 1. أخطاء موحدة

| الرمز | المعنى |
|---|---|
| `NOT_AUTHENTICATED` | لا جلسة |
| `NOT_A_MEMBER` | المستخدم ليس عضواً نشطاً |
| `INSUFFICIENT_PERMISSION` | الإذن غير متوفر (`detail.permission`) |
| `BRANCH_OUT_OF_SCOPE` | الفرع خارج نطاق المستخدم |
| `SUBSCRIPTION_READ_ONLY` | الشركة في وضع القراءة فقط |
| `VALIDATION_FAILED` | `detail.errors: [{field, code}]` |
| `NOT_FOUND` | — |
| `DOCUMENT_NOT_DRAFT` | محاولة تعديل/ترحيل مستند غير مسودة |
| `PERIOD_CLOSED` | التاريخ في فترة مقفلة |
| `UNBALANCED_ENTRY` | قيد غير متوازن |
| `CREDIT_LIMIT_EXCEEDED` | تجاوز حد الائتمان (`detail.limit, detail.balance`) |
| `BATCH_REQUIRED` | صنف متتبع بلا تشغيلة |
| `INSUFFICIENT_BATCH_QTY` | مرتجع شراء/تحويل يتجاوز كمية التشغيلة |
| `APPROVAL_REQUIRED` | يحتاج موافقة مشرف (`detail.reason`) |
| `INVALID_APPROVER` | PIN المشرف خاطئ أو لا يملك الإذن |
| `TERMINAL_NOT_ACTIVE` | جهاز POS غير معتمد |
| `DUPLICATE` | قيمة فريدة مكررة (`detail.field`) |
| `IN_USE` | لا يمكن الحذف/الإيقاف لوجود حركات |
| `RATE_LIMITED` | تجاوز حد الطلبات؛ HTTP 429 (`detail.retry_after` بالثواني) — TRD 07 §1 |

التحذيرات غير المانعة تُعاد في `warnings: [{code, detail}]` (مثل `NEGATIVE_STOCK`, `RATE_STALE`, `EXPIRED_BATCH`).

رموز `detail.errors[].code` الخاصة بالمحاسبة (T002) تُذكر مع حقلها، ومنها: `no_fiscal_period` (`{field:'date'}` من `assert_period_open` حين لا توجد فترة للتاريخ، و`{field:'fiscal_year'}` من الأرصدة الافتتاحية حين لا توجد سنة حالية)، `system_only`، `cash_box_branch` (`{field:'branch_id', line}` أو `{row, field:'branch'}`: حساب خزينة على غير فرعها)، `parent_mismatch` و`system` (شكل الدليل في `account_upsert`)، `control_account` (حساب مراقبة، قرار المالك 2026-12-01: `{field:'account_id', line}` من `journal_save_draft` و`journal_post`، أو `{row, field:'account'}` من `opening_balances_validate` و`opening_balances_apply`)، `too_many_lines` (`{field:'lines'|'rows', max}`).

## 2. الموافقات
موافقة المدير تتم على خطوتين (قرار 2026-11-25، لأن رفض الطلب يلغي عدّاد محاولات PIN معه):
1. `approval_request(p_company_id, p_approver_member_id, p_pin, p_permission) returns jsonb` — لأي عضو نشط؛ لا ترفض أبداً عند PIN خاطئ أو مقفل بل تعيد `{ok:false, code:'INVALID_APPROVER', locked_until?}` فيُحفظ العدّاد (5 أخطاء ⇒ قفل 5 دقائق). عند النجاح تعيد `{ok:true, approval_token, expires_at}`: رمز لمرة واحدة صالح 120 ثانية، مربوط بالشركة والمعتمِد والإذن والمستخدم الطالب.
2. الدوال التي قد تحتاج موافقة تقبل `p_approval jsonb default null` = `{token}`؛ تتحقق عبر `private.verify_approval(p_company, p_approval, p_perm)` التي تستهلك الرمز وتسجّل المعتمِد (`mizan.approver_id`) في التدقيق، أو ترمي `INVALID_APPROVER`. لا يُفحص PIN في أي مسار يرمي خطأ.

## 3. المنصة والإعداد

| الدالة | الإذن | الوصف |
|---|---|---|
| `onboarding_create_company(p_payload)` | مستخدم مسجّل | ينشئ الشركة، الفرع والمخزن الرئيسيين، دليل الحسابات من القالب، الربط، السلاسل، العضوية (owner)، السنة والفترات، قائمة الأسعار الافتراضية، العميل النقدي، المخزن الانتقالي. (بلا `p_company_id`) |
| `company_update_settings` | `settings.manage` | |
| `branch_upsert` / `warehouse_upsert` | `settings.manage` | يتحقق من حد الفروع في الباقة |
| `member_invite` / `member_update` / `member_suspend` | `members.manage` | |
| `member_accept_invite(p_token)` | مستخدم مسجّل | |
| `member_set_pin(p_pin)` | العضو نفسه | يخزّن `crypt(pin, gen_salt('bf'))` |
| `terminal_register(p_branch_id, p_fingerprint, p_name)` | `pos.use` | يُنشئ جهازاً `pending` |
| `terminal_approve` / `terminal_revoke` | `settings.manage` أو مدير الفرع | |
| `role_override_set` | owner | تشغيل/إيقاف الأذونات الحساسة: `pos.price.override` و`sales.discount.approve` و`inventory.cost.view` لأي دور، و`inventory.items.manage` و`inventory.prices.manage` لدور `branch_manager` فقط (غيره ⇒ `VALIDATION_FAILED {field:'role'}`)؛ الافتراضي غير ممنوح؛ التعديل يُسجَّل في التدقيق |
| `exchange_rate_set(p_currency, p_rate)` | `rates.manage` | |
| `audit_log_list(p_filters)` | `audit.view` | |
| `share_link_create(p_doc_type, p_doc_id)` / `share_link_revoke` | إذن قراءة المستند | |
| `public_document_view(p_token)` | **anon** | المستند المرتبط بالرمز فقط؛ لا يقبل `company_id` |
| `admin_company_list`, `admin_subscription_activate`, `admin_subscription_extend`, `admin_company_suspend` | `platform_admins` | بيانات الاشتراك فقط |

## 4. الحسابات

| الدالة | الإذن |
|---|---|
| `account_upsert`, `account_deactivate` | `accounting.accounts.manage` |
| `account_mapping_set` | `accounting.accounts.manage` |
| `journal_save_draft`, `journal_post`, `journal_reverse` | `accounting.journal.post` |
| `voucher_save_draft`, `voucher_post`, `voucher_cancel` | `cash.vouchers.post` (نوع expense ⇒ `cash.expense.post` متاح للمالك ومدير الفرع) |
| `fiscal_period_close`, `fiscal_period_reopen` | `accounting.period.close` / owner |
| `fiscal_year_close` | `accounting.period.close` |
| `opening_balances_validate(p_rows)` (قراءة فقط، `p_write = false`: نفس فحص الصفوف بلا كتابة؛ يقبل صيغة الدفعات) | `accounting.opening` |
| `opening_balances_apply(p_rows)` (مصفوفة = قيد واحد كما كان؛ أو دفعة من استيراد) | `accounting.opening` |
| `opening_balances_undo(p_reason)` (عكس كل قيود الأرصدة الافتتاحية للسنة الحالية) | `accounting.opening` + المالك فقط (آلية `fiscal_period_reopen`) |
| `cash_account_upsert(p_cash_account jsonb)` (خزينة/حساب بنكي: إنشاء مع حسابه الفرعي تحت 111/112، إعادة تسمية، إيقاف برصيد صفر فقط) | `accounting.accounts.manage` (وعلى فرع الخزينة) |
| `tax_upsert` | `accounting.settings.manage` (المالك والمحاسب والمحاسب الخارجي) |

- `journal_save_draft` / `journal_post` وفقدان الاستجابة (T002-D): مفتاح اختياري `request_id` في `p_entry` لقيد يدوي **جديد** يُخزَّن في `journal_entries.client_request_id` (فهرس فريد جزئي مع الشركة)؛ غير uuid ⇒ `request_id/invalid`؛ مع `id` يُتجاهل. التكرار: لمستخدم آخر ⇒ `DUPLICATE {field:'request_id'}`؛ تاريخ أو فرع أو سطور مختلفة (الحساب، الفرع، الجانب، المبلغ بعملة السطر، العملة، الطرف) أو قيد معكوس ⇒ `request_id/conflict`؛ غير ذلك ⇒ `{id, status, replayed:true}` بلا كتابة ولا تدقيق. يُبحث عن التكرار بعد التفويض وفحص شكل الطلب وقبل فحوص الحالة الحالية (حساب أُوقف أو لم يعد موجوداً)، وفترة مقفلة لا تمنع الرد المكرر. `journal_post` لقيد يدوي مرحّل له مفتاح ورحّله المستدعي نفسه ⇒ نتيجة الترحيل الأول + `replayed:true` (warnings فارغة)؛ وكل حالة أخرى غير مسودة `DOCUMENT_NOT_DRAFT`. المحرّك والقيود الآلية بلا مفتاح. وكذلك `voucher_save_draft` (T002-D): التكرار قبل فحوص الحالة (صندوق أو حساب موقوف)، والسند الملغى ⇒ `request_id/conflict`.
- `opening_import_batches` (T002-D): القراءة لمن له `accounting.opening` ونطاقه الشركة كلها (المالك أو كل الفروع)؛ العضو المحدود بفروع لا يقرأ صفاً، وحالات المنع تأتيه من `opening_balances_validate`.
- `voucher_save_draft` / `voucher_post` وفقدان الاستجابة (idempotency): مفتاح اختياري `request_id` (uuid) في `p_voucher` لسند **جديد**؛ يُخزَّن في `vouchers.client_request_id` وفهرس فريد جزئي `(company_id, client_request_id)`. غير uuid ⇒ `VALIDATION_FAILED {field:'request_id', code:'invalid'}`؛ مع `id` (تعديل مسودة) يُتجاهل. إذا وُجد سند في الشركة بالمفتاح نفسه (إعادة محاولة، بعد فحص الإذن ونطاق الفرع للسند المخزَّن): أنشأه مستخدم آخر ⇒ `DUPLICATE {field:'request_id'}`؛ يختلف عن الطلب في النوع أو المبلغ أو الصندوق أو الصندوق المحوَّل إليه أو الحساب المقابل/التصنيف أو الطرف أو التاريخ (إن أُرسل) ⇒ `VALIDATION_FAILED {field:'request_id', code:'conflict'}`؛ غير ذلك ⇒ يُعاد شكل النتيجة نفسه `{id, status, replayed:true}` بحالة السند المخزَّنة (draft/posted) بلا كتابة ولا حدث تدقيق. السباق المتزامن يحسمه الفهرس الفريد بالمنطق نفسه. `voucher_post` لسند `posted` له `client_request_id` وقام بترحيله المستدعي نفسه يعيد نتيجة الترحيل الأول `{id, number, status, journal_entry_id, warnings:[], replayed:true}` بلا كتابة أو تدقيق؛ وكل حالة أخرى غير مسودة تبقى `DOCUMENT_NOT_DRAFT`. التوقيعات لم تتغير.
- الأرصدة الافتتاحية على دفعات (أكثر من ~1000 سطر): `p_rows` إما مصفوفة (السلوك القديم كما هو: قيد واحد `source_id` = السنة المالية، حد 1000 سطر) أو كائن `{import_id: uuid, batch_no, batch_count (1..50), rows: [...]}` (كائن بلا أي من هذه المفاتيح يبقى `rows/invalid`). أخطاء الشكل `VALIDATION_FAILED {field: import_id|batch_no|batch_count|rows, code:'invalid'}`. كل دفعة قيد متوازن مستقل (`source_type='opening'`، بتاريخ أول يوم في السنة، سطر 3214 لكل فرع غير متوازن، حد 1000 سطر للقيد بالخطأ نفسه `rows/too_many_lines`). الدفعات بالترتيب: غير التالية ⇒ `{field:'batch_no', code:'out_of_order', expected:n}`. إعادة دفعة مطبّقة من المستخدم نفسه وبالصفوف نفسها (عدد الصفوف و md5 نص `rows` القانوني) ⇒ النتيجة الأصلية + `replayed:true` بلا كتابة ولا تدقيق ولا عدّ في حد الطلبات؛ صفوف مختلفة أو مستخدم آخر أو استيراد متراجَع عنه ⇒ `{field:'import_id', code:'conflict'}`؛ `batch_count` مختلف عن أول دفعة ⇒ `{field:'batch_count', code:'conflict'}`. استيراد واحد لكل سنة: قيود افتتاحية مرحّلة لا تخص هذا الاستيراد (استيراد آخر أو تطبيق قديم) ⇒ `DUPLICATE {field:'source_id'}` (والمسار القديم يرفض كذلك إذا وُجدت دفعات). النتيجة: نتيجة اليوم + `import {import_id, batch_no, batch_count, complete}`؛ تحذير `OPENING_NOT_ZERO` في الدفعة الأخيرة فقط، وقبلها `OPENING_INCOMPLETE {applied, batch_count}`. حد الطلبات (10/ساعة للشركة) يُحسب للمسار القديم وللدفعة 1 فقط. apply وundo يأخذان قفل المعاملة `opening:<company>`. `validate` بصيغة الدفعة يضيف `import {import_id, batch_no, batch_count, applied, expected, state: next|replay|out_of_order, opening_balance}` (`opening_balance` = رصيد 3214 الآن، يجمع منه التطبيق فروق الدفعات غير المطبّقة ليعرض `OPENING_NOT_ZERO` قبل التطبيق) (out_of_order ليس خطأ هنا: التطبيق يفحص كل الدفعات قبل تطبيق الأولى)، و`already_applied` = قيود افتتاحية مرحّلة للسنة لا تخص هذا الاستيراد. حالة الاستيراد في `opening_import_batches`.
- استيراد غير مكتمل من سنة مالية سابقة (T002-C، migration 20261216000003): صفوف `opening_import_batches` غير متراجَع عنها لسنة انتهت قبل اليوم (بتوقيت الشركة) وعدد دفعاتها المطبّقة أقل من `batch_count`. ما دام موجوداً يرفض `opening_balances_apply` (المصفوفة وصيغة الدفعات، ودفعة لاحقة من الاستيراد القديم نفسه لأنه لا يُكمَل في السنة الجديدة) بـ `VALIDATION_FAILED {field:'opening', code:'incomplete_previous_year', fiscal_year:<أول يوم في تلك السنة>, applied, batch_count}`، ويبلّغ `opening_balances_validate` الخطأ نفسه بلا كتابة. الفحص بعد القفل وبعد البحث عن إعادة الإرسال: إعادة إرسال دفعة مطبّقة من الاستيراد القديم (رد مفقود) تعيد نتيجتها المحفوظة. الاستيراد المكتمل من سنة سابقة لا يمنع شيئاً.
- `fiscal_year_close` (T002-C، قرار المالك 2026-12-01): يرفض إقفال سنة فيها استيراد أرصدة افتتاحية لم يكتمل (غير متراجَع عنه، دفعاته المطبّقة أقل من `batch_count`) بـ `VALIDATION_FAILED {field:'opening', code:'incomplete_import', applied, batch_count}`، فلا تصل الشركة إلى سنة مقفلة باستيراد لا يمكن التراجع عنه. يأخذ قفل الشركة نفسه الذي تأخذه دوال الأرصدة الافتتاحية (`opening:<company>`) قبل أقفال السنة والفترات، فلا تفلت دفعة تُطبَّق في اللحظة نفسها من الفحص. رفض التراجع `year_closed` يبقى فرعاً احتياطياً.
- `opening_balances_undo(p_company_id, p_reason)`: المالك فقط (`INSUFFICIENT_PERMISSION {permission:'owner'}`)، السبب إلزامي ≤ 500 (`reason/invalid`)، شركة قابلة للكتابة، حد 10/ساعة للشركة (`rpc:opening_balances_undo`). يعكس كل قيد `opening` مرحّل في السنة المالية الحالية بقيد عكسي بتاريخ القيد نفسه (`reversal_of`، والأصل `reversed`)، فإن كانت فترته مقفلة ⇒ `PERIOD_CLOSED`. لا شيء ⇒ `VALIDATION_FAILED {field:'opening', code:'nothing_to_undo'}`. يعلّم صفوف `opening_import_batches` بـ `undone_at` (لا تُحذف) فيُقبل استيراد جديد بعده؛ حدث تدقيق واحد `opening_undo` بالسبب ومعرّفات القيود. يعيد `{reversed, entry_ids, fiscal_year}`. إذا وُجد استيراد غير مكتمل من سنة سابقة يُتراجع عنه هو أولاً (قيوده هو فقط، كل قيد عكسي بتاريخه في تلك السنة؛ سنة مقفلة ⇒ `PERIOD_CLOSED {date, reason:'year_closed'}` وفترة مقفلة ⇒ `PERIOD_CLOSED` من المحرّك، ولا يُفتح شيء)، و`fiscal_year` في النتيجة وحدث التدقيق يذكر السنة، فإن بقيت قيود افتتاحية لهذه السنة يلزم تراجع ثانٍ. الاستيراد المكتمل من سنوات سابقة لا يُمس. `journal_reverse` ما زال يرفض القيود الافتتاحية (`source_type/not_reversible`).
- `account_mapping_set` يرفض ربط المفتاح `interbranch` بغير حسابه (1155) وربط 1155 بأي مفتاح آخر: `{field:'account_id', code:'system_only'}`.
- حسابات المراقبة (T003 Task CA، migration 20261218000002، قرار المالك 2026-12-01): `accounts.is_control` للحسابات 1141 (`inventory`) و1131 (`ar`) و2111 (`ap`) و1133 (عملاء الجملة، لنشاط الجملة فقط)؛ لا تقبل سطراً يدوياً ولا رصيداً افتتاحياً مباشراً، وتتغذى من مستندات المخزون ومن شاشات العملاء والموردين (مستندات وسندات تحمل طرفاً). التنفيذ في الخادم: `journal_save_draft` يرفض السطر (بالحساب أو بمفتاح `account_key` الذي يشير ربطه، في الشركة أو أي فرع، إلى حساب مراقبة) بـ `VALIDATION_FAILED {field:'account_id', code:'control_account', line:<n>}` وتُعدّ الأخطاء من حالة اليوم فلا تمنع إعادة الرد المكرر (`request_id`)؛ و`journal_post` يعيد الفحص قبل المحرّك (مسودة حُفظت قبل رفع العلم لا تُرحَّل) ولا يمس مسار إعادة الرد لقيد مرحّل. الأرصدة الافتتاحية: الصف على حساب مراقبة ⇒ `{row, field:'account', code:'control_account'}` في `validate` و`apply` (المصفوفة والدفعات) ولا يُكتب شيء (الفحص في `private.opening_rows` المشترك). `voucher_save_draft` و`voucher_post`: حساب المراقبة ليس حساباً مقابلاً حراً (`counter_account_id/not_allowed`، كالحساب النظامي)؛ السند بطرف يرحّل عبر المحرّك إلى `ar`/`ap` كما كان. `private.post_journal` (قيود المستندات والسندات بطرف وما بعدها) لم يتغير ولا يفحص العلم. `account_upsert` لا يقرأ `is_control` (لا يُضبط ولا يُمسح، يُتجاهل إن أُرسل)، وحساب المراقبة لا يصير مجموعة ولا يقبل حسابات تحته ولا يتغير نوعه أو عملته أو كوده أو أبوه (نفس رموز الحساب النظامي: `immutable`، `code/system`، `parent_id/not_group`)؛ و`account_deactivate` ⇒ `IN_USE {reason:'system'}` (1133 بلا `system_key` فالعلم وحده يحميه). العلم يُنسخ من قالب الدليل (`private.coa_templates.is_control`، والعمود الأخير `is_control` في `docs/accounting/chart-of-accounts.csv`) عند إنشاء الشركة، وتُحدَّث الشركات القائمة في الـ migration نفسه على صفوف القالب فقط (بلا مساس بتعديلات الشركة). `account_mapping_set` (R11/R12، الدور لا الحساب فقط؛ الهدف يجب أن يطابق نوع المفتاح وجهته: ar/inventory أصل مدين، ap التزام دائن، ولا يخدم حساب مراقبة مفتاحين، ولا يُقبل هدف يخدمه مفتاح آخر (شركة أو أي فرع) أو يسمّيه حساباً لضريبة أو بند مسودة سند كحساب مقابل): المفاتيح `ar` و`ap` و`inventory` (على مستوى الشركة أو الفرع) تُربط بحساب `is_control` أصلاً، أو بحساب فرعي نشط عادي بلا أي حركة (لا سطر قيد مرحّل أو معكوس ولا سطر مسودة، وليس صندوقاً ولا حساباً بمفتاح نظامي آخر) فيصير مراقبة في المعاملة نفسها مع حدث تدقيق `control_flag_set {key, account_id, branch_id}`؛ حساب له حركة ⇒ `{field:'account_id', code:'control_account_required'}`. أي مفتاح آخر على حساب مراقبة ⇒ `{field:'account_id', code:'control_account'}`. الحساب المربوط سابقاً يبقى مراقبة. (R13) وهدف هو مراقبة أصلاً لا يُقبل إلا لدوره هو: مفتاحه النظامي يساوي المفتاح، أو المفتاح مربوط به فعلاً (شركة أو أي فرع)، أو هو 1133 والمفتاح `ar`، أو حساب مراقبة ما زال فارغاً (بلا مفتاح نظامي ولا ربط ولا سطور ولا مسودات)؛ غير ذلك `control_account_required`. يُقفل صف الحساب `for update` قبل فحص الحركة. `tax_upsert` يرفض حساب مراقبة حساباً للضريبة (`not_allowed`). وتُوسَّع التعبئة الرجعية في الـ migration لتعلّم أي حساب هو اليوم هدف ربط ar/ap/inventory (شركة أو فرع)، ثم يوقف الـ migration كله بخطأ يسمّي الشركة والحساب والمفتاح/الضريبة إن كان حساب مراقبة يخدم دوراً آخر. صيغ uuid في سطور المسودة (أقواس، بلا شرطات) تُقارَن بعد توحيدها. نتيجة معروفة: الرصيد الافتتاحي لكل عميل/مورد يدخل مع شاشات T004/T005، والمخزون الافتتاحي مع المخزون.
- `account_upsert`: نوع الحساب الفرعي = نوع أبيه (`type/parent_mismatch`)؛ كود الحساب النظامي ومكانه ثابتان (`code/system`)، وكذلك مجموعات القالب (1، 11، 111، 112، 115، 2، 21، 5، 51، …) ولا تُوقف؛ حسابات الإيرادات والمصروفات بالجنيه فقط (`currency/not_allowed`).

## 5. الأصناف والمخازن

| الدالة | الإذن |
|---|---|
| `item_upsert(p_company_id, p_item jsonb)` — الصنف + الوحدات + الباركودات + الأسعار | `inventory.items.manage` |
| `item_prices_bulk_update(p_company_id, p_scope jsonb, p_percent numeric)` | `inventory.prices.manage` |
| `price_list_upsert(p_company_id, p_price_list jsonb)` | `inventory.prices.manage` |
| `branch_price_set(p_company_id, p_branch_id, p_price_list_id, p_item_unit_id, p_price numeric)` (`p_price` null يحذف السعر الخاص) | `inventory.prices.manage` + نطاق الفرع |
| `barcode_generate(p_company_id, p_item_unit_id) returns text` | `inventory.items.manage` |
| `stock_transfer_save_draft`, `stock_transfer_send`, `stock_transfer_receive(p_lines)`, `stock_transfer_cancel` | `inventory.transfer` (+ نطاق الفرع لكل طرف) |
| `stock_count_start`, `stock_count_record(p_lines)`, `stock_count_submit`, `stock_count_post` | `inventory.count` / `inventory.count.post` |
| `stock_adjustment_post` | `inventory.adjust` |
| `opening_stock_validate(p_company_id, p_rows jsonb)`, `opening_stock_apply(p_company_id, p_rows jsonb)` | `inventory.opening` **و** `inventory.cost.view` (+ نطاق فرع كل مخزن) |

القراءة المركّبة (بدل الاستعلامات المتعددة):
- `item_lookup(p_company_id, p_query text, p_branch_id uuid, p_price_list_id uuid default null)` — بحث بالباركود (مطابقة تامة) أو الرمز (مطابقة تامة بلا اعتبار لحالة الأحرف) أو الاسم (`name_ar % p_query` أو احتواؤه)، مع السعر المحسوب بالجنيه للفرع. دالة قراءة (`private.authorize(..., p_write = false)`): عضوية فعّالة + نطاق الفرع `p_branch_id` (`BRANCH_OUT_OF_SCOPE`)؛ الكتالوج مقروء لكل أعضاء الشركة عبر RLS فلا إذن أضيق. لا تعيد التكلفة أبداً.
- `scale_barcode_parse(p_company_id uuid, p_barcode text) returns jsonb` — نفس منطق الواجهة (`parseScaleBarcode` في `src/lib/pos/scale-barcode.ts`) ويشاركها ملف الحالات `src/lib/pos/scale-vectors.json`؛ للاختبار والتحقق الخادمي. دالة قراءة (`private.authorize(..., p_write = false)`): عضوية فعّالة فقط، بلا فرع وبلا إذن أضيق (`NOT_A_MEMBER` / `NOT_AUTHENTICATED`). الإعداد `companies.settings.scale_barcode = {prefixes, item_code_length, value_kind ('weight'|'price'), decimals}` وكل مفتاح اختياري (الافتراضي: البادئات `20`–`29`، 5 خانات، `weight`، خانات عشرية 3 للوزن و2 للسعر)؛ مفتاح موجود وغير صالح (بادئة ليست خانتين، طول خارج 1–9، نوع مجهول، خانات عشرية خارج 0..طول القيمة) ⇒ لا يُقرأ أي باركود. النتيجة `{scaleCode, kind, value}` أو `null` (SQL NULL) إن لم يكن الباركود ملصق ميزان صالحاً لهذه الشركة: ليس 13 رقماً لاتينياً، أو بادئة غير مهيأة، أو خانة تحقق EAN-13 خاطئة (لا يُفسَّر أبداً كصنف). `scaleCode` بالصيغة القانونية لـ `items.scale_code` (أصفار بادئة محذوفة، والأصفار وحدها `0`) ويُقارَن نصاً لا رقماً؛ و`value` نص عشري بعدد الخانات المهيأ (`1.250`، `15.00`) مبني من الخانات دون تقريب.

### 5.1 تفاصيل الكتالوج والأسعار (T003 Task 1)

- **`item_upsert`**: `p_item = {id?, code, name_ar, name_en?, category_id?, kind ('stock'|'service'), base_unit_id, price_currency ('SDG'|'USD'), tax_id?, track_batches, is_weighed, scale_code?, expiry_alert_days?, min_stock?, is_active?, units:[{unit_id, factor, barcodes:[text]}], prices:[{price_list_id, unit_id, price}]}`. الإنشاء يتطلب `code, name_ar, base_unit_id, units`. التعديل (`id`): المفتاح الموجود يغيّر الحقل (`null` يمسح الحقول الاختيارية)، والغائب يبقى. `units` الموجود = **المجموعة الكاملة** لوحدات الصنف: الوحدة الأساسية بمعامل 1 إلزامية (`units/base_unit_required`، `units[i].factor/base_factor`)، ووحدة غابت تُحذف مع باركوداتها وأسعارها (`IN_USE {field:'units', reason:'referenced'}` إن استُخدمت في مستند). `barcodes` لوحدة (إن وُجد المفتاح) = مجموعة باركودات تلك الوحدة الكاملة؛ و`prices` (إن وُجد) = المجموعة الكاملة لأسعار القوائم. الباركود فريد داخل الشركة: تكراره على وحدتين أو صنفين ⇒ `DUPLICATE {field:'barcode', barcode}`؛ والرمز فريد بلا اعتبار لحالة الأحرف ⇒ `DUPLICATE {field:'code'}`؛ ورمز الميزان ⇒ `DUPLICATE {field:'scale_code'}`. الصنف الموزون يتطلب `scale_code` (أرقام فقط) ولا يقبله غير الموزون؛ يُخزَّن بصيغة قانونية بلا أصفار بادئة (`00123` = `123`، والأصفار وحدها `0`) فلا يتعايش الرمزان؛ على قارئ باركود الميزان أن يحوّل حقل رمز الصنف إلى رقم ويقارنه بهذا النص. الخدمة لا تتتبع التشغيلات. تعديل `track_batches` أو الوحدة الأساسية لصنف عليه حركات مخزون ⇒ `IN_USE {field, reason:'has_moves'}`؛ أما معامل وحدة غير أساسية فيجوز تغييره (الكميات مخزّنة بالوحدة الأساسية). تغيير `price_currency` لصنف له أسعار قوائم يتطلب `inventory.prices.manage` ويشترط أن تستبدل الحمولة نفسها **كل** الأسعار: غياب `prices` ⇒ `IN_USE {field:'price_currency', reason:'has_prices'}`، وسعر (قائمة، وحدة) أُعيد إرساله بالقيمة نفسها ⇒ `reason:'prices_unchanged'`، ووجود أسعار فرع ⇒ `reason:'has_branch_prices'`؛ ويُسجَّل التغيير حدث تدقيق `price_currency_change {from, to}`. سعر قيمته `0` لا يُعدّ «بلا تغيير» (الصفر واحد في العملتين). ولتغيير «5 جنيه ← 5 دولار» فعلياً: خطوتان، `{id, price_currency, prices: []}` ثم `{id, prices}`. حذف وحدة لها أسعار قوائم أو فروع (بإغفالها من `units`) يتطلب أيضاً `inventory.prices.manage`، وإن كان لها سعر فرع خارج نطاق المستدعي ⇒ `BRANCH_OUT_OF_SCOPE` (كما في `branch_price_set`). `barcode_generate` و`branch_price_set` يقفلان الصنف ثم يعيدان التحقق من وجود الوحدة (`NOT_FOUND` إن حُذفت أثناء الانتظار). كتابة أسعار عبر `item_upsert` (صنف جديد بأسعار، أو قيم/مجموعة مختلفة) تتطلب أيضاً `inventory.prices.manage` (`INSUFFICIENT_PERMISSION {permission}`)؛ إرسال الأسعار نفسها دون تغيير لا يتطلبه. حد الباركودات 20 للوحدة. أخطاء التحقق `VALIDATION_FAILED {errors:[{field, code}]}` وأسماء الحقول المتداخلة `units[i].factor` و`units[i].barcodes[j]` و`prices[i].price` (الفهارس من 0). النتيجة `{id, code, created, units:[{item_unit_id, unit_id, factor, barcodes}], warnings}`.
- **`price_list_upsert`**: `p_price_list = {id?, name_ar, name_en?, is_default?, is_active?}`؛ جعل قائمة افتراضية يُلغي الافتراضية السابقة؛ لا تُلغى الافتراضية مباشرة (`is_default/last_default`) ولا تُعطَّل (`is_active/default_list`)؛ الاسم فريد (`DUPLICATE {field:'name_ar'}`). النتيجة `{id, name_ar, is_default, is_active}`.
- **`branch_price_set`**: سعر الوحدة في قائمة لفرع، يتقدم على سعر القائمة في `item_lookup`؛ `p_price = null` يحذفه؛ النتيجة `{branch_id, price_list_id, item_unit_id, price, deleted}`.
- **`item_prices_bulk_update`**: `p_scope = {price_list_id (إلزامي), category_id?}` (التصنيف وتصنيفاته الفرعية)، `p_percent` من −90 إلى 500 (4 خانات عشرية). السعر الجديد `round_money(price × (1 + percent/100), 2)` بعملة الصنف؛ الأسعار الخاصة بالفروع لا تُمس (استثناء صريح يدوي). النتيجة `{updated, price_list_id, category_id, percent}`؛ حدث تدقيق `bulk_price_update`؛ حد الطلبات `rpc:item_prices_bulk_update` = 20 في الساعة للشركة؛ سعر لا يتسع له `numeric(20,4)` بعد النسبة ⇒ `VALIDATION_FAILED {field:'percent', code:'overflow'}` دون تغيير شيء.
- **`barcode_generate`**: EAN-13 بالبادئة `04` وعشر خانات وخانة تحقق، فريد في الشركة، **يُخزَّن** على وحدة الصنف ويُعاد نصاً؛ بعد 20 باركوداً للوحدة ⇒ `VALIDATION_FAILED {field:'item_unit_id', code:'too_many_barcodes'}`. تكرار الباركود عند سباق متزامن يحمل `barcode` أيضاً. سياسة قراءة `branch_item_prices`: `can_access_branch` (سعر الفرع يراه من يصل إلى فرعه فقط).
- **`item_lookup`**: النتيجة `{price_list_id, items:[{id, code, name_ar, name_en, kind, base_unit_id, price_currency, tax_id, track_batches, is_weighed, scale_code, expiry_alert_days, match ('barcode'|'code'|'name'), matched_item_unit_id, units:[{item_unit_id, unit_id, name_ar, factor, barcodes, price:{amount, native, currency, source ('branch'|'list')}|null}]}], warnings}`؛ الأصناف الفعّالة فقط، الأفضل أولاً (باركود، رمز، اسم بالتشابه)، حتى 20. `amount` بالجنيه: سعر الفرع إن وُجد وإلا سعر القائمة (الافتراضية أو `p_price_list_id`)؛ صنف USD ⇒ `round_to_step(price_usd × current_rate, companies.settings.price_rounding_step)` (بلا خطوة ⇒ `round_money`)، صنف SDG ⇒ `round_money(price, 2)`؛ وحدة بلا سعر ⇒ `price: null`. التحذيرات: `RATE_MISSING` (صنف USD ولا سعر صرف: `amount` فارغ) و`RATE_STALE` (السعر أقدم من 24 ساعة).

### محرك المخزون (T003 Task 3، migration 20261218000004) — دوال `private` فقط، لا RPC عامة
المستندات (افتتاحي، تحويل، جرد، إتلاف، بيع، شراء) تستدعيها داخل معاملتها بعد `private.authorize`؛ لا تُنفَّذ من API.
- **`private.lock_items(p_items uuid[])`**: `select … for no key update` على صفوف `items` بترتيب `id` تصاعدياً. على كل مستند متعدد الأصناف استدعاؤها قبل أول حركة. المحرك نفسه يقفل صف الصنف بالنمط ذاته (`for no key update`، ولا أثر لذلك بعد `lock_items`) فلا يسبقه `item_upsert` (R18). **لماذا NO KEY UPDATE لا UPDATE (I-N1):** صف مستند أو تشغيلة يُدرج ويشير إلى الصنف يأخذ `FOR KEY SHARE` عليه، و`FOR UPDATE` يتعارض معه فيتشابك مستندان يُدرجان قبل استدعاء المحرك (40P01)؛ `NO KEY UPDATE` لا يتعارض مع KEY SHARE، فللمستند أن **يُدرج سطوره قبل القفل**، لكنه يتعارض مع نفسه ومع `FOR UPDATE` الذي تأخذه `item_upsert` و`barcode_generate` و`branch_price_set` على صف الصنف، فيبقى حارس `track_batches` / الوحدة الأساسية / `kind` في `item_upsert` متسلسلاً مع المحرك (كلتاهما تقفلان الصف ثم تقرآن ما بنت عليه). ترتيب الأقفال: صف المستند ← `lock_items` ← صف الصنف (المحرك) ← صف `item_costs` ← صفوف الأرصدة ← فترة المحاسبة `for share` ← صف التسلسل (آخراً داخل `post_journal`). لا RPC في T002 تنتظر قفل صنف أو مخزون وهي تحمل قفلاً محاسبياً، فلا دورة ممكنة. مستند يحرّك أكثر من صنف بلا `lock_items` قد يتشابك مع آخر بترتيب معاكس.
- **`private.apply_stock_move(p_company, p_branch, p_warehouse, p_item, p_batch, p_base_qty, p_unit_cost_base, p_move_type, p_source_type, p_source_id, p_source_line_id, p_at, p_cost_amount numeric default null) returns jsonb`** `{move_id, cost_base, cost_amount, warnings:[{code, detail}]}`. `p_base_qty > 0` وارد و`< 0` صادر (≤ 6 خانات). `p_move_type` ∈ `purchase_receipt, sale_return, transfer_in, opening` (وارد فقط)، `sale, purchase_return, transfer_out, write_off` (صادر فقط)، `count_adjust` (أيهما) وإلا `base_qty/wrong_direction`. أخطاء `VALIDATION_FAILED {errors:[{field, code}]}` بحقول `company_id, branch_id, warehouse_id (not_found | branch_mismatch), item_id (not_found | not_stock), batch_id (required | not_tracked | not_found), base_qty, unit_cost_base, cost_amount (invalid | conflict | not_inbound | transit | overflow), move_type, source_type, source_id, at`؛ `EXPIRED_BATCH {batch_id, expiry_date}` عند `expired_batch_policy = 'block'`؛ وما يرفعه `post_journal` (مثل `PERIOD_CLOSED`) فيُلغى كل شيء. المخزن العادي يتبع فرع الحركة؛ المخزن الانتقالي يقبل أي فرع. **لا يحمل أي خطأ من المحرك رقم تكلفة:** مبلغ أو تكلفة أو متوسط لا يُخزَّن يُرفض بـ `VALIDATION_FAILED {field:'cost_amount', code:'overflow'}`، والمتوسط يُقصّ عند 0 فلا يصل إلى قيد CHECK الخام الذي يطبع الصف.
  - **عقد المستدعي (R17، تُراجَع المستندات اللاحقة عليه):** يرحّل المستند إلى حساب `inventory` (بالمفتاح) **بالضبط** `cost_amount` الذي أعاده المحرك لهذه الحركة: موجب = مدين (وارد)، سالب = دائن (صادر)، والطرف الآخر من قيد المستند عليه. المحرك يرحّل وحده قيد فرق التكلفة فقط. `cost_amount` بخانتين.
  - الحالة لكل صنف في `item_costs`: `avg_cost_base` (A، 10 خانات) و`stock_value_base` (V، خانتان، قيمة الصنف الدقيقة في الدفاتر على مستوى الشركة)؛ **Q = كمية الصنف في المخازن العادية فقط، والبضاعة في الطريق ليست جزءاً من V ولا من Q (R19)**؛ n = |q|:
    - وارد Q ≥ 0: `cost_amount = round(q×c, 2)` (أو `p_cost_amount` بعينه)؛ V += المبلغ؛ `A = round(V/(Q+q), 10)`.
    - وارد Q < 0: المستند يرحّل المبلغ نفسه؛ القيمة المستهدفة بعد الحركة: متبقٍ r = Q+q > 0 ⇒ `round(r×c, 2)` و`A = c`؛ r = 0 ⇒ 0 وA كما هو؛ r < 0 ⇒ `round(r×A, 2)` وA كما هو. المحرك يرحّل قيد **الموازنة** `المستهدف − (V + المبلغ)` بمفتاحي `cogs` و`inventory` (`source_type = 'stock_cost_diff'`، `source_id` = الحركة، على فرع الحركة): مدين `cogs` ودائن `inventory` حين يكون سالباً، والعكس حين يكون موجباً، ولا قيد عند الصفر. هو يمتص كل سنت تقريب تراكم أثناء السالب. ينطبق على `transfer_in` كذلك.
    - صادر Q > 0 وQ−n > 0: `cost_amount = −round(n×A, 2)`؛ V −= المبلغ؛ `A = round(V/(Q−n), 10)`. **كل صادر هكذا، `transfer_out` منه، بلا حالة خاصة.**
    - صادر Q−n = 0: `cost_amount = −V` (كل القيمة المتبقية) وV = 0 وA كما هي. صادر يعبر الصفر: الجزء الموجب يأخذ كل V، والسالب `round((n−Q)×A, 2)`، والمبلغ = −(V + ذلك)، وV = −ذلك. صادر Q ≤ 0: `−round(n×A, 2)`، وA ثابتة.
  - **البضاعة في الطريق (R19):** كل حركة إلى المخزن الانتقالي أو منه **كمية فقط**: `cost_amount = 0`، ولا تلمس V ولا A ولا Q ولا آخر تكلفة، ولا قيد، ولا يرحّل المستند شيئاً إلى `inventory` عنها (صف التكلفة يحفظ المتوسط الحالي للعلم فقط). `p_unit_cost_base` يُتجاهل و`p_cost_amount` مرفوض (`cost_amount/transit`). عقد المستندات (ينفّذه Task 5) كلما كان الإرسال والاستلام معاملتين منفصلتين، وللتحويل بين مخزنين من الفرع نفسه كذلك:
    - **إرسال:** `transfer_out` من المصدر (صادر عادي بمبلغ X) + `transfer_in` إلى المخزن الانتقالي (كمية فقط)؛ يرحّل المستند **مدين `goods_in_transit` / دائن `inventory` بـ X**.
    - **استلام:** `transfer_out` من الانتقالي (كمية فقط) + `transfer_in` إلى الوجهة (وارد عادي) مع `p_cost_amount` = الجزء المتناسب من X؛ يرحّل المستند **مدين `inventory` / دائن `goods_in_transit`** بذلك المبلغ بعينه. **آخر استلام، أو شطب العجز** (`write_off` من الانتقالي، مدين خسارة / دائن `goods_in_transit`)، **يأخذ المتبقي**، فيصير رصيد `goods_in_transit` صفراً تماماً لكل سطر تحويل.
  - **الثوابت:** (1) رصيد `inventory` في القيود المرحّلة = Σ `stock_value_base` بالتمام في كل خطوة، والبضاعة في الطريق بينها، إن رحّلت المستندات `cost_amount`؛ ورصيد `goods_in_transit` = Σ مبالغ التحويلات المفتوحة ويعود إلى صفر تام بعد استلامها أو شطبها؛ (2) صنف Q ≥ 0 ⇒ |V − Q×A| ≤ 0.01 **ضمن المدى المدعوم |Q| < 10⁸ بالوحدة الأساسية** (A بعشر خانات، فخطأ التقريب Q×5×10⁻¹¹؛ **خارج المدى** يضعف الحد إلى 0.005 + Q×5×10⁻¹¹ — حدّ موثّق لا فحص، ولا ينكسر (1) ولا (3) بأي حجم؛ للأصناف التي تُقاس بالغرام أو بالمليلتر فكّر في وحدة أساسية أكبر)؛ (3) Q = 0 ⇒ V = 0. (لا ينطبق «دائماً» إلا بشرط العقد.) `inventory_adjust` يبقى لفروقات الجرد (Task 6).
  - `p_unit_cost_base = null` لوارد ⇒ المتوسط الحالي (زيادة جرد)؛ إن لم يكن للصنف تكلفة (أو كان المتوسط 0) ⇒ التكلفة 0 وتحذير `ZERO_COST`، ويُرجَع `ZERO_COST` أيضاً لصادر صنف لم تُعرف له تكلفة قط. صفر صريح مقبول بلا تحذير. الصادر يتجاهل `p_unit_cost_base`. وارد بلا تكلفة أو بـ `p_cost_amount` لا يغيّر `last_cost_base`.
  - **`p_cost_amount` (مُلحَق في آخر المعاملات):** للوارد فقط، ≥ 0 بدقة المال (خانتان)، لا يجتمع مع `p_unit_cost_base`، ومرفوض للمخزن الانتقالي. `cost_amount` = هو بعينه، و`c = round(p_cost_amount / q, 10)` للمتوسط ولأهداف الرصيد السالب. به يأخذ استلام التحويل حصته من المبلغ المُرسَل ويستعيد المرتجع مبلغه الأصلي.
  - **عقد العكس:** الحركات لا تتغير؛ المستند الذي يلغي حركة يعمل حركة معاكسة. عكس صادر (مرتجع بيع): مرّر `p_cost_amount` = |`cost_amount` الأصلي| أو جزءه المتناسب، وللمرتجع الجزئي الأخير مرّر **المبلغ المتبقي** لا مبلغاً متناسباً جديداً حتى تجمع الأجزاء المبلغ الأصلي بالسنت؛ فيعود V بما رُحِّل بالضبط (لا ادّعاء «بالسنت لكل جزء»: التناسب يقرّب كل جزء على حدة). عكس وارد (مرتجع شراء، إلغاء استلام) صادرٌ بالمتوسط **الحالي**: يرحّل المستند فرق المبلغ الأصلي إلى حساب فروقات المشتريات بنفسه.
  - التحذيرات: `NEGATIVE_STOCK {item_id, warehouse_id, batch_id, balance}` (رصيد المفتاح مخزن/صنف/تشغيلة بعد صادر < 0)؛ `EXPIRED_BATCH {batch_id, expiry_date}` لصادر `sale` أو `transfer_out` من تشغيلة منتهية (بتوقيت الشركة)، ولا يطال الإتلاف ولا تسوية الجرد ولا المرتجعات ولا الصادر من المخزن الانتقالي؛ `ZERO_COST {item_id}`.
  - **سرية التكلفة:** `cost_base` و`cost_amount` بيانات تكلفة؛ أي RPC عامة تمرّر نتيجة المحرك يجب أن تحذفهما لمن لا يملك `inventory.cost.view`.
  - القيد المحاسبي للحركة يكتبه المستند المصدر بحسب العقد أعلاه (ولا يكتب قيد فرق التكلفة).
- **`private.allocate_fefo(p_company, p_warehouse, p_item, p_base_qty, p_at date) returns table(batch_id, base_qty, expired)`**: `p_at` تاريخ الشركة المحلي للبيع (مطلوب، وإلا `VALIDATION_FAILED {field:'at'}`). أقرب انتهاءً أولاً (بلا تاريخ آخراً) من الأرصدة الموجبة فقط؛ ما لا يغطيه المخزون يُضاف إلى آخر تشغيلة في التوزيع (تصير سالبة)، وبلا رصيد موجب يذهب إلى آخر تشغيلة بترتيب FEFO (ما له صف رصيد في المخزن أولاً) وبلا أي تشغيلة `VALIDATION_FAILED {field:'batch', code:'no_batch'}`. صنف لا يتتبع التشغيلات ⇒ صف واحد بلا تشغيلة. للقراءة فقط. **سياسة `warn` (الافتراضية):** المنتهية تدخل بترتيب FEFO (أولاً) وتُعلَّم `expired = true`. **سياسة `block`:** المنتهية تُتخطى ويُوزَّع من المخزون السليم؛ فإن لم يكفِ السليم **ووُجد** رصيد موجب منتهٍ في المخزن (فالتغطية تحتاجه) ⇒ `EXPIRED_BATCH {item_id, requested, fresh, expired}`؛ وإن لم يوجد منتهٍ فالنقص يذهب سالباً إلى آخر تشغيلة سليمة (D2: لا يُرفض بيع لقلة المخزون).
- **القراءة**: `stock_balances` و`stock_moves` لمن يصل إلى فرع المخزن/الحركة (الانتقالي لكل عضو)؛ `batches` و`item_warehouse_settings` لكل عضو؛ `item_costs` و`stock_move_costs` و`v_stock_moves_costed` لمن يملك `inventory.cost.view` فقط (وللحركة نطاق الفرع). لا كتابة مباشرة لأي دور API.

### 5.2 سرية التكلفة في قراءات المحاسبة (T003 Task CC، قرار المالك O5، R20)

من لا يملك `inventory.cost.view` لا يعرف تكلفة المخزون من أي مسار محاسبي. الترحيل `20261218000005_acc_cost_confidentiality`:

- **حساب حساس:** `accounts.is_cost_sensitive` (لاصق). يرفعه `account_mapping_set` عند ربط أحد المفاتيح `inventory, cogs, goods_in_transit, inventory_loss, inventory_adjust` بحساب (تدقيق `cost_flag_set` بـ`{key, account_id, branch_id}`) ولا يخفضه شيء؛ لا يقبله `account_upsert`. القالب والـCSV وملء الشركات القائمة (كتلة `BEGIN/END BACKFILL T003-CC` المتماثلة مع اختبار pgTAP) يحملونه.
- **قيد مقيّد** = فيه سطر على حساب حساس (للمسودة: السطر في `draft_lines` بمفتاح `account_key` أو بمعرّف `account_id`). المحمول `private.entry_cost_restricted(company, entry, draft)` (security definer، stable) يُستدعى من سياستي `journal_entries_select` و`journal_lines_select` فقط: `inventory.cost.view OR not restricted`؛ والحكم حيّ (إعادة ربط مفتاح لاحقاً تقيّد القيود السابقة). قيود العكس وإقفال السنة مقيّدة بالتبعية.
- **التقارير** (`report_general_ledger`, `report_trial_balance`, `report_income_statement`, `report_balance_sheet`, `report_cash_movement`, `report_tax`, `report_fx_differences`, `report_interbranch`): لمن لا يملك الإذن تُرفض الميزانية وميزان المراجعة وقائمة الدخل وكشف حساب حساس بـ`INSUFFICIENT_PERMISSION` وتفصيل `{"code":"cost_restricted"}` إذا كان نطاق التقرير يلمس قيداً مقيّداً (المحمول `private.report_scope_restricted`، غير ممنوح للمستخدمين؛ وداخل دوال التقارير يُختبر القيد المقيّد بـ`NOT EXISTS` مباشر لا باستدعاء المحمول لكل صف)؛ أما الأستاذ العام لحساب غير حساس والنقدية والضريبة وفروق الصرف والتسوية بين الفروع فتُستبعد فيها أسطر القيود المقيّدة ويحمل الناتج `restricted_lines_omitted: true`. `journal_reverse` يرفض قيداً مقيّداً بالرمز نفسه. `audit_log_list` يحجب صفوف `journal_lines` و`journal_entries` المقيّدة (ومسودات تسمّي حساباً حساساً) عمّن لا يملك الإذن.
- **الأرصدة الافتتاحية [R21]:** لا يُقبل صف افتتاحي على `goods_in_transit` (حسابه أو أي حساب رُبط به المفتاح) لأي مستخدم: `{row, field:'account', code:'system_account'}` في `private.opening_rows` (الصيغتان، المصفوفة والدفعات، ولا يُكتب شيء). ومن لا يملك `inventory.cost.view` يُرفض صفه على أي حساب حساس بـ`cost_restricted`؛ وما دامت بيانات الافتتاح للشركة فيها قيد مقيّد (قيد افتتاحي مقيّد، أو قيد مقيّد فيه سطر على 3214 — المحمول `private.opening_cost_restricted`، حكم حيّ) فإن `opening_balances_validate` و`apply` و`undo` تُرفض بالرمز نفسه قبل أي جواب فيه مبلغ (`opening_balance`، الفرق، رصيد `OPENING_NOT_ZERO`) ويُعاد الفحص قبل الإرجاع في `validate` و`apply` (يتراجع كل ما كُتب)، ويأتي فحص `apply` الأول بعد قفل الافتتاح، وسياسة `opening_import_batches` لا تُظهر صفاً (والمحمول يبدأ من أسطر حساب 3214 ومن القيود الافتتاحية بالفهارس)، و`audit_log_list` يحجب صفوف الجدول وأحداث `opening_apply`. الحجب شركة كاملة لأن `result` كل دفعة يحمل رصيد 3214 الكلي.
- **المسودات [R22]:** `journal_post` و`journal_save_draft` (معرّف موجود، وإعادة الإرسال بـ`request_id`) تُرجعان `cost_restricted` عند مسودة مقيّدة أنشأها غير المستدعي لمن لا يملك الإذن، بعد التفويض وقبل أي تحقق يعتمد المحتوى (فلا `UNBALANCED_ENTRY` بمجاميعها ولا كتابة فوقها ولا ترحيل). المنشئ يحتفظ بمسودته ويقرؤها ما دام هو آخر من حفظها (سياسة `journal_entries_select`: `status = 'draft' and created_by = المستدعي and coalesce(updated_by, created_by) = المستدعي`؛ إن عدّلها غيره لم يعد يقرؤها ولا يرحّلها ولا يكتب فوقها)؛ وبعد الترحيل تسري القاعدة 4.
- **ربط مفاتيح التكلفة [R23]:** `account_mapping_set` للمفاتيح الخمسة يشترط `inventory.cost.view` (وإلا `cost_restricted`)؛ وللمفاتيح `cogs` و`inventory_loss` و`inventory_adjust` حساب مصروف، و`goods_in_transit` حساب أصل، وليس صندوقاً نقدياً ولا حساباً يحمل مفتاحاً نظامياً آخر ولا حساباً رُبط به مفتاح آخر (على مستوى الشركة أو الفرع) ولا حساب ضريبة مدخلات/مخرجات، وإلا `{field:'account_id', code:'cost_account_type'}`؛ وبالعكس: مفتاح غير مفاتيح التكلفة (مثل `salaries_expense`) لا يُربط بحساب حساس للتكلفة (`cost_account_type`)، و`tax_upsert` يرفض حساباً حساساً للتكلفة (`not_allowed`)؛ و`inventory` يبقى بقواعد T003 Task CA. حارس الترحيل (`GUARD T003-CC`) يوقف الترحيل عند ربط قائم يخالف ذلك.
- **تقرير الضريبة [R24]:** `report_tax` يُرفض (`cost_restricted`) عندما تُحذف منه أسطر قيد مقيّد؛ النقدية وفروق الصرف والتسوية بين الفروع تبقى بالحذف والعلامة `restricted_lines_omitted`.
- **لم تتغير:** `fiscal_year_close` (يُرجع معرّفات فقط)، `voucher_*`، `private.post_journal`، `account_upsert`. تواقيع الدوال العامة كما هي (لا دالة عامة جديدة).
- **قراءة الأرصدة الافتتاحية [جولة 3]:** كل مبلغ تعيده `opening_balances_validate/apply` يُقرأ في متغيّر قبل الحارس الأخير ولا يُقرأ أي مبلغ في عبارة بعده (كل عبارة plpgsql لقطة جديدة تحت READ COMMITTED)؛ والـ`return` يستعمل متغيّرات فقط.
- **التطبيق:** رسالة `errors.costRestricted` (للتقارير والعكس والافتتاحي والربط) وتنبيه `accounting.reports.restrictedOmitted` (يذكر أن الأرصدة من الأسطر الظاهرة فقط) ورسالتا `field.system_account` و`field.cost_account_type` (ar/en) وسطر ملاحظة في تصدير CSV.


### 5.3 المخزون الافتتاحي (T003 Task 4، migration 20261218000006)

- **المدخل**: `p_rows` مصفوفة صفوف `{warehouse_code, item_code, unit, qty, unit_cost, batch_no?, expiry_date?}` أو الكائن `{request_id?, rows:[...]}` (نمط T002: `request_id` اختياري)؛ 1..5000 صف (`rows/too_many_rows {max}`)؛ مفتاح آخر في الكائن ⇒ `{field:<key>, code:'unknown'}`. `unit` اسم وحدة الصنف (`name_ar` أو `name_en`)، و`unit_cost` لوحدة الصف (صفر صريح مقبول)؛ `qty` موجب بستة خانات عشرية كحد أقصى.
- **الصلاحية (قرار)**: `inventory.opening` **و** `inventory.cost.view` معاً، لأن إدخال الكميات بتكلفتها هو كتابة تكلفة والقيد الناتج مقيّد (Task CC)؛ من يملك الأول دون الثاني (محاسب سُحبت منه رؤية التكلفة) ⇒ `INSUFFICIENT_PERMISSION {permission:'inventory.cost.view'}`. `validate` دالة قراءة (لا تكتب)، و`apply` تكتب (`SUBSCRIPTION_READ_ONLY`، `BRANCH_OUT_OF_SCOPE` لفرع كل مخزن).
- **أخطاء الصفوف** `VALIDATION_FAILED {errors:[{row, field, code}]}` (الصف من 1؛ `validate` يعيدها في `errors` مع `valid:false`؛ `apply` يرفض ولا يكتب شيئاً): `warehouse` (`required|invalid|not_found|transit|inactive`)، `item` (`required|invalid|not_found|not_stock|inactive|duplicate_row|already_opened`)، `unit` (`required|invalid|not_found`)، `batch_no` (`BATCH_REQUIRED` لصنف متتبع بلا تشغيلة، `not_tracked`, `invalid`)، `expiry_date` (`invalid|not_tracked|conflict`: تشغيلة موجودة بتاريخ آخر)، `qty` و`unit_cost` (`invalid`, و`required|overflow` للتكلفة)، و`fiscal_year/no_fiscal_period`. تُقطع القائمة عند 500 خطأ (`truncated` في `validate`).
- **الأثر**: حركة `move_type = 'opening'` لكل صف (`source_type = 'opening_stock'`، `source_id` = المستند) عبر `private.apply_stock_move` بـ`p_unit_cost_base = round(unit_cost / factor, 10)` والكمية الأساسية `qty × factor`؛ تشغيلة جديدة تُنشأ بتاريخ صلاحيتها؛ **قيد واحد** `source_type = 'opening_stock'` بتاريخ أول يوم من السنة المالية الحالية (`PERIOD_CLOSED` إن أُقفلت فترته): مدين `inventory` ودائن `opening_balance` لكل فرع على حدة بمجموع `cost_amount` التي أعادها المحرك بالضبط (لا قيد إن كانت التكاليف كلها صفراً). مصدر القيد ليس `opening` عمداً فلا تحسبه أدوات الأرصدة الافتتاحية ولا يعكسه `opening_balances_undo`. الاستلام داخل رصيد سالب يولّد قيد فرق التكلفة من المحرك نفسه.
- **مرة واحدة لكل (مخزن، صنف، تشغيلة)**: مفتاح له حركة `opening` سابقة ⇒ `already_opened`، ومكرر داخل الحمولة ⇒ `duplicate_row` (رصيد قائم من حركات أخرى لا يمنع). التصحيح بتسوية مخزون (Task 6).
- **القفل والتكرار**: قفل `pg_advisory_xact_lock('opening:<company>')` قبل أي قراءة أو ترحيل (كأرصدة الحسابات الافتتاحية وإقفال السنة)، ثم `lock_items` فالمحرك فالقيد. `request_id` مكرر لنفس المستخدم وبالصفوف نفسها ⇒ النتيجة نفسها + `replayed:true` بلا كتابة ولا تدقيق ولا عدّ للحد؛ لمستخدم آخر ⇒ `DUPLICATE {field:'request_id'}`؛ بصفوف أخرى ⇒ `request_id/conflict`. حد الطلبات `rpc:opening_stock_apply` = 10 في الساعة للشركة.
- **النتيجة** `{id, entry_id, entry_date, rows, items, value, warnings}`؛ `value` رقم تكلفة لا يُعاد إلا لمن يملك `inventory.cost.view` (وهو كل مستدعٍ هنا)؛ لا `cost_base` ولا `cost_amount` لكل حركة. جدول `stock_openings` (رأس المستند) بلا تكلفة، وبصمة `rows_hash` لا يقرؤها إلا من يملك الصلاحيتين.

## 6. المبيعات

| الدالة | الإذن |
|---|---|
| `customer_upsert`, `customer_deactivate` | `sales.customers.manage` |
| `sales_quote_save`, `sales_quote_to_invoice` | `sales.invoice.create` |
| `sales_invoice_save_draft(p_payload)` | `sales.invoice.create` |
| `sales_invoice_post(p_invoice_id, p_approval)` | `sales.invoice.post` (+ `sales.credit.override` / `sales.discount.approve` عند الحاجة) |
| `sales_invoice_cancel(p_invoice_id, p_reason)` | `sales.invoice.cancel` |
| `sales_return_post(p_payload, p_approval)` | `sales.return.post` |
| `customer_receipt_post(p_payload)` — تحصيل + تخصيص + فرق عملة | `sales.receipt.post` |
| `customer_statement(p_customer_id, p_from, p_to)` | `sales.customers.view` |

## 7. نقطة البيع (TRD 04)

| الدالة | الإذن |
|---|---|
| `pos_bootstrap(p_terminal_id)` — حزمة البيانات الكاملة للجهاز | `pos.use` + جهاز نشط |
| `pos_delta(p_terminal_id, p_since)` — التغييرات منذ آخر تحديث + سعر الصرف الحالي؛ تُستدعى عند الأحداث فقط (TRD 04 §3) | `pos.use` |
| `pos_sync(p_terminal_id, p_batch jsonb)` — ورديات، حركات درج، فواتير، مرتجعات، إقفالات | `pos.use` (التفويض بالعضو المسجّل في كل مستند) |
| `pos_shift_open`, `pos_shift_close` (مسار متصل؛ بدون اتصال تمر عبر `pos_sync`) | `pos.use` |
| `sync_issue_resolve(p_issue_id, p_action, p_payload)` | `pos.sync.resolve` (مدير فرع/محاسب) |

## 8. المشتريات

| الدالة | الإذن |
|---|---|
| `supplier_upsert` | `purchases.suppliers.manage` |
| `purchase_order_save`, `purchase_order_from_shortages(p_warehouse_id)` | `purchases.order.create` |
| `purchase_invoice_save_draft`, `purchase_invoice_post`, `purchase_invoice_cancel` | `purchases.invoice.post` |
| `purchase_return_post` | `purchases.return.post` |
| `supplier_payment_post` | `purchases.payment.post` |

## 9. الموارد البشرية

| الدالة | الإذن |
|---|---|
| `employee_upsert`, `employee_salary_set`, `employee_component_set` | `hr.employees.manage` |
| `attendance_record(p_rows)`, `attendance_import(p_rows)` | `hr.attendance.manage` |
| `advance_create`, `advance_installment_postpone` | `hr.advances.manage` |
| `payroll_run_create(p_month, p_branch_id)` — يحسب السطور | `hr.payroll.prepare` |
| `payroll_line_adjust` | `hr.payroll.prepare` |
| `payroll_run_approve` — قيد الاستحقاق | `hr.payroll.post` |
| `payroll_run_pay(p_cash_account_id, p_employee_ids)` | `hr.payroll.post` |

## 10. التقارير (قراءة فقط، `p_write = false`)

`report_owner_dashboard`, `report_sales_summary`, `report_item_profitability`, `report_shift_z`, `report_ar_aging`, `report_ap_aging`, `report_stock_balances`, `report_stock_valuation`, `report_item_card`, `report_low_stock`, `report_expiry`, `report_slow_moving`, `report_trial_balance`, `report_income_statement`, `report_balance_sheet`, `report_general_ledger`, `report_cash_movement`, `report_tax`, `report_fx_differences`, `report_interbranch`, `report_payroll_summary`.

- كل دالة تقرير تقبل `p_filters jsonb` (الفترة، الفروع، …) وتُرشّح الفروع بتقاطع المطلوب مع نطاق المستخدم.
- التقارير المالية/التكلفة تتحقق من `reports.profit.view` أو `inventory.cost.view`.
- تقارير المحاسبة الثمانية (`report_trial_balance`, `report_income_statement`, `report_balance_sheet`, `report_general_ledger`, `report_cash_movement`, `report_tax`, `report_fx_differences`, `report_interbranch`) توقيعها كلها `(p_company_id uuid, p_filters jsonb)` وتشترط جميعها `reports.profit.view`. `report_interbranch` (`p_filters {as_of?, branch_ids?}`) يعرض رصيد جاري الفروع (1155) لكل فرع مقابل كل فرع، ومطابقة كل زوج فروع، ومجموع الشركة.

## 11. الدوال الداخلية المشتركة (`private`)

| الدالة | الغرض |
|---|---|
| `authorize` (`p_perm = null` ⇒ عضوية ونطاق واشتراك فقط), `is_member`, `can_access_branch`, `has_permission`, `role_grants`, `company_write_allowed`, `check_approval` (فحص PIN بلا رمي، يستخدمه `approval_request` فقط), `verify_approval` (يستهلك رمز الموافقة) | التفويض |
| `next_number` | الترقيم |
| `assert_period_open`, `first_open_date` | الفترات |
| `ensure_fiscal_year(company, date) returns uuid` | السنة المالية التي تحوي التاريخ؛ تُنشأ السنة التالية لآخر سنة عند الحاجة (12 فترة مفتوحة)، وإلا null |
| `current_rate(company, currency, at)` (`at` إلزامي بلا قيمة افتراضية)، `rate_age_minutes(company, currency, at)` | سعر الصرف الساري وعمره |
| `post_journal(p_company uuid, p_branch uuid, p_date date, p_source_type text, p_source_id uuid, p_description text, p_lines jsonb) returns uuid` | إنشاء قيد متوازن من أي وحدة؛ حد 1000 سطر للقيد يشمل كل سطر (سطر التقريب وسطور جاري الفروع التي يضيفها المحرّك): `lines/too_many_lines` |
| `reverse_journal(company, entry, date, reason, allow_opening default false) returns uuid` | قيد عكسي لقيد مرحّل (لا يُعكس قيد إقفال السنة أبداً، ولا الافتتاحي إلا بـ `allow_opening = true` الذي يمرّره `opening_balances_undo` وحده) |
| `mapped_account(company, branch, key) returns uuid` | حساب مفتاح نظامي: ربط الفرع أولاً ثم الشركة؛ غيابه `account_mapping/missing` |
| `allocate_settlement(company, voucher, allocations jsonb, at) returns numeric` | تسوية مستندات بسند قبض/صرف مع فرق العملة `round(المبلغ × سعر الدفع) − round(المبلغ × سعر المستند)` |
| `document_allocated(company, document_type, document_id) returns numeric` | ما سوّته السندات المرحّلة من مستند |
| `compute_tax(amount, rate, inclusive) returns table(net, tax)` | حساب الضريبة شاملة/غير شاملة |
| `apply_stock_move(...)` | حركة + رصيد + تكلفة متوسطة |
| `allocate_fefo(company, warehouse, item, base_qty)` | توزيع التشغيلات |
| `round_money`, `round_to_step` | التقريب |
| `audit_trigger`, `audit_event` | التدقيق |

هذه هي المساعدات المبررة لأنها تُستدعى من أكثر من RPC أو من سياسات RLS؛ لا تُضاف دوال مساعدة أخرى إلا بمبرر مماثل.
