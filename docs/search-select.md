# القائمة القابلة للبحث (SearchSelect) وأماكن استبدالها

## المكوّن

`src/components/ui/SearchSelect.tsx`، يعمل مع `useUiMessages().select`. منطق البحث ولوحة المفاتيح في `search-select-model.ts`، والتوثيق التقني في `src/components/ui/README.md`. المعاينة في `/design/components`.

- **البحث:** يبحث في الاسم والرمز (`hint`) وكلمات إضافية مخفية (`keywords`). يكفي أن تظهر كل كلمة من الكلمات المكتوبة، بأي ترتيب، فكتابة «مصروف مياه» تجد «مصروف الكهرباء والمياه».
- **توحيد الإملاء العربي:**
  - أ / إ / آ تُعامَل كلها كـ «ا»، والتاء المربوطة «ة» كـ «ه»، والألف المقصورة «ى» كـ «ي».
  - التشكيل والتطويل لا يؤثران في البحث.
  - الأرقام العربية تساوي الأرقام اللاتينية، فـ «٥١٠١» تجد 5101.
- **لوحة المفاتيح:** الأسهم، و Home/End، و PageUp/PageDown، و Enter يختار المظلَّل أو النتيجة الوحيدة، و Escape يغلق القائمة ويعيد الاختيار السابق. لا يُرسَل النموذج بـ Enter ما دامت القائمة مفتوحة.
- **المجموعات والخيارات المعطّلة:** المجموعات تظهر بعناوين (`group`) مثل الأصول والمصروفات. الخيار المعطّل (`disabled`) يظهر ولا يُختار، كالحسابات الرئيسية.
- **طريقتا الاستعمال:**
  - حقل متحكَّم به: `value` و `onChange`.
  - حقل نموذج عادي: `name` و `defaultValue`، ويرسل المكوّن القيمة في حقل مخفي.
- **القائمة تطفو فوق الصفحة:** لا تقصّها خلية جدول ولا نافذة حوار، وتنقلب إلى الأعلى إذا لم يتسع لها المكان أسفل الحقل. تُرسَم أول 80 نتيجة، ويظهر تحتها عدد النتائج المتبقية مع تنبيه للكتابة لتضييق البحث.
- **زر المسح:** `clearable` يضيف زراً لتفريغ الحقل الاختياري، مثل «كل المخازن».
- **القوائم الثابتة القصيرة تبقى `Select` العادية:** الحالة، وطريقة الدفع، والعملة، واللغة.

مثال لحقل متحكَّم به:

```tsx
const ui = useUiMessages();
<SearchSelect label={t("account")} messages={ui.select} placeholder={t("accountChoose")} required
  value={accountId} onChange={setAccountId}
  options={accounts.map((a) => ({ value: a.id, label: a.name, hint: a.code, group: a.typeName, disabled: a.isControl }))} />
```

ومثال لحقل نموذج:

```tsx
<SearchSelect label={t("kind")} name="kind" defaultValue={kinds[0]?.id} messages={ui.select}
  options={kinds.map((k) => ({ value: k.id, label: expenseLabel(k, t, locale), hint: k.code }))} />
```

## الأماكن المقترح استبدالها

في الشاشات خارج مكتبة المكونات 88 قائمة منسدلة:

| التصنيف | العدد |
|---|---|
| أولوية عالية | 20 |
| أولوية متوسطة | 41 |
| تبقى كما هي | 27 |

المسارات أدناه نسبية إلى `src/features/<الوحدة>/components/`.

### أولوية عالية (20)

قوائم تكبر بلا حد في متجر حقيقي: الحسابات والعملاء والفئات.

| الملف:السطر | الحقل | ملاحظات |
|---|---|---|
| accounting/JournalEditor.tsx:196 | حساب سطر القيد | داخل خلية جدول، والحسابات الرئيسية معطّلة: استعمل `labelHidden` و `disabled` |
| accounting/ReportFilters.tsx:56 | حساب كشف الحساب | فلتر يُرسَل في نموذج: `name`، ومطلوب |
| accounting/MappingsManager.tsx:107 | حساب الربط | متحكَّم به، وأول خيار فارغ |
| accounting/ExpenseForm.tsx:98 | نوع المصروف | نموذج، والقيمة الافتراضية أول نوع |
| accounting/ChartOfAccounts.tsx:250 | الحساب الأب | مطلوب |
| accounting/VouchersManager.tsx:196 | الحساب المقابل | نموذج `name=counter` |
| accounting/TaxesManager.tsx:117 | حساب ضريبة المخرجات | نموذج، وأول خيار «الافتراضي» |
| accounting/TaxesManager.tsx:121 | حساب ضريبة المدخلات | نموذج |
| sales/SaleForm.tsx:622 | العميل | متحكَّم به، ويتضمن العميل النقدي |
| sales/CollectForm.tsx:166 | العميل المدين | متحكَّم به |
| sales/QuoteForm.tsx:257 | العميل | العميل الموقوف موسوم بذلك |
| inventory/ItemForm.tsx:166 | الفئة | شجرة: اجعل المسار في `hint` أو `group` بدل الشرطات «—» |
| inventory/CategoriesManager.tsx:105 | الفئة الأب | شجرة، وأول خيار «بلا أب» |
| inventory/PriceListsManager.tsx:254 | الفئة | أول خيار «الكل» |
| inventory/ItemsList.tsx:129 | فلتر الفئة | يغيّر الرابط عبر router، و `clearable` |
| inventory/settings/VoucherReasons.tsx:163 | حساب السبب | أول خيار «بلا حساب» |
| inventory/stock/CountStart.tsx:84 | فئة الجرد | أول خيار «كل الفئات» |
| inventory/reports/views-reports.tsx:175 | فلتر الفئة في التقارير | نموذج، وقد تأتي قيمة غير صالحة من الرابط |
| pos-review/IssueActions.tsx:245 | العميل | أول خيار «بلا عميل» |
| pos/PosDialogs.tsx:253 | الحساب المقابل في حركة الصندوق | على فرع الكاشير `feat/pos-manual-entry` |

### أولوية متوسطة (41)

قوائم يضيفها المستخدم وتكون قصيرة عادة: المخازن والفروع والصناديق وقوائم الأسعار والضرائب والوحدات والدفعات.

| الوحدة | الملفات والأسطر |
|---|---|
| المحاسبة (7) | CashAccountsManager:142 الفرع · ReportFilters:39 الفرع · MappingsManager:104 النطاق · ExpenseForm:105 الصندوق · JournalEditor:177 الفرع · VouchersManager:183 الصندوق، و :190 الصندوق المستلم |
| المبيعات (8) | SaleForm:620 المخزن، و :686 الصندوق · ReturnForm:133 الصندوق · CollectForm:168 الصندوق · QuoteForm:255 الفرع، و :275 قائمة الأسعار · CustomerOpening:155 الفرع · CustomerForm:200 قائمة الأسعار |
| المخزون (19) | ItemForm:170 الضريبة، و :211 الوحدة الأساسية، و :233 الوحدات، و :448 الفرع، و :451 قائمة الأسعار · PriceListsManager:251 القائمة · WriteOffEditor:122 · LabelsPrint:238 و :241 · VoucherEditor:124 و :126 السبب · CountStart:78 · CountSheet:227 الدفعة (خلية) · OpeningEntry:225 المخزن (خلية) · DocLinesEditor:165 الدفعة (خلية) · TransferEditor:134 و :137 · VoucherWarehouseFilter:13 · views-reports:168 |
| المنصة (3) | PosEntry:202 الفرع · QuickButtonsEditor:76 الفرع · WarehousesManager:193 الفرع |
| أخرى (4) | pos-review/IssueActions:229 الدفعة · audit/AuditLog:50 المستخدم · components/AppShell.tsx:162 مبدّل الشركة، و :177 مبدّل الفرع |

### تبقى قائمة عادية (27)

قوائم ثابتة وقصيرة:
- **الحسابات والمبيعات:** نوع الصندوق، والعملة، والمستوى، وطريقة الدفع والاسترداد، واللغة، وحالة العميل.
- **المخزون والتسعير:** نوع الصنف وحالته، وسبب الإتلاف، وتخطيط الملصق، ووحدة الصنف الواحد.
- **المنصة والإعدادات:** الدور والخطة ونوع النشاط، وإعدادات الميزان والإيصال.
- **سجل التدقيق:** الإجراء. قائمة الجداول (23 اسماً ثابتاً) مرشحة اختيارياً للبحث لطولها.

## ملاحظات للتطبيق

- **قوائم لا تُعرض إلا بأكثر من خيار:** QuickButtonsEditor وفرع LabelsPrint و PosEntry. أبقِ الشرط كما هو.
- **قيمة الفلتر غير الموجودة في القائمة:** إذا جاءت قيمة من الرابط ليست بين الخيارات، يعرض الحقل نصه البديل (`placeholder`) ويُبقي القيمة في الحقل المخفي.
- **مثال الاستبدال الأول:** ابدأ بسطر القيد في JournalEditor، فهو داخل خلية جدول وفيه حسابات معطّلة، وإن عمل هناك فهو صالح للبقية.
