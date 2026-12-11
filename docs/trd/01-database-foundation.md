# TRD 01 — أساس قاعدة البيانات

> **[قرار تقني]** = قرار للمراجعة قبل التنفيذ.

## 1. الاصطلاحات

| البند | القاعدة |
|---|---|
| الأسماء | lowercase snake_case، الجداول بالجمع (`sales_invoices`)، بلا أسماء مقتبسة |
| المفاتيح الأساسية | `id uuid primary key default gen_random_uuid()` **[قرار تقني]** — UUID لأن نقطة البيع تُنشئ معرّفات بدون اتصال، ولتفادي كشف الأعداد في الروابط. الأجهزة تُنشئ UUIDv7 (مرتّب زمنياً) لتحسين أداء الفهارس |
| الوقت | `timestamptz` دائماً؛ التواريخ المحاسبية `date` |
| المال | `numeric(20,4)` للمبالغ، `numeric(20,8)` لأسعار الصرف، `numeric(20,6)` للكميات **[قرار تقني]**. لا `float` إطلاقاً |
| الحالات والأنواع | `text` + `check (... in (...))` بدل enum (أسهل في التعديل) |
| الأعمدة المشتركة | `company_id uuid not null`، `created_at`، `created_by uuid`، `updated_at`، `updated_by` |
| المفاتيح الأجنبية | كلها مفهرسة؛ `on delete restrict` افتراضياً |
| الحذف | لا حذف فعلي للبيانات الرئيسية؛ `is_active boolean` |
| النصوص المترجمة | `name_ar text not null`, `name_en text` |

## 2. المخططات (Schemas)

| المخطط | المحتوى | مكشوف للـ Data API |
|---|---|---|
| `public` | الجداول + دوال RPC العامة | نعم |
| `private` | دوال التفويض والمساعدات الداخلية والترحيل المشترك | لا |
| `audit` | `audit.log` | لا (القراءة عبر RPC) |

- كل دالة في `private` بـ `security definer` و`set search_path = ''` وأسماء مؤهلة كاملة (`public.items`).
- كل migration تُنشئ دوال في `private` أو `audit` تنتهي بسحب `execute` من `public, anon, authenticated` **على هذه الدوال بأسمائها فقط**. لا يُستخدم `revoke ... on all functions in schema private` لأنه يسحب صلاحية دوال RLS الثلاث (`is_member`، `can_access_branch`، `has_permission`) الممنوحة لـ `authenticated` فتتعطل كل قراءة (قرار 2026-11-26). فحص الثوابت 08 يتحقق من الحالتين.

## 3. المنصة والعزل

```sql
companies (id, name, activity_type, base_currency 'SDG', status, trial_ends_at,
           subscription_ends_at, max_branches, settings jsonb, ...)
branches (id, company_id, code, name_ar, name_en, address, phone, is_active, settings jsonb)
warehouses (id, company_id, branch_id, code, name_ar, is_default_sales, is_active)
pos_terminals (id, company_id, branch_id, code, name, status ('pending','active','revoked'),
               device_fingerprint, approved_by, last_seen_at, last_sync_at)
company_members (id, company_id, user_id → auth.users, role, all_branches boolean,
                 status ('invited','active','suspended'), pin_hash, invited_email,
                 pos_pin_hash, pos_pin_failed_count, pos_pin_locked_until)   -- رمز البيع منفصل عن رمز الاعتماد (T004)
member_branches (member_id, branch_id)          -- عند all_branches = false
roles (code primary key, name_ar)               -- ثابتة: owner, branch_manager, cashier, ...
role_permissions (role_code, permission)        -- ثابتة من migration
company_role_overrides (company_id, role_code, permission, granted boolean)  -- الأذونات الحساسة القابلة للتشغيل/الإيقاف
platform_admins (user_id)
profiles (user_id, full_name, phone, locale, last_company_id)
```

## 4. دوال التفويض (المسموح بها كمساعدات — PRD 00 §6.2.7)

```sql
-- تُستخدم في سياسات RLS (قراءة)
private.is_member(p_company uuid) returns boolean
private.can_access_branch(p_company uuid, p_branch uuid) returns boolean
private.has_permission(p_company uuid, p_perm text) returns boolean

-- تُستدعى في أول كل RPC كتابة؛ ترمي استثناء عند الفشل وتعيد member_id
private.authorize(p_company uuid, p_perm text, p_branch uuid default null,
                  p_write boolean default true) returns uuid
```

`authorize` تتحقق بالترتيب: `auth.uid()` غير فارغ ← عضو نشط ← الإذن (الدور + التعديلات) ← نطاق الفرع ← إذا `p_write`: حالة الشركة في (`trial`,`active`,`past_due`).

## 5. نمط RLS [قرار تقني]

لكل جدول أعمال:

```sql
alter table public.X enable row level security;
alter table public.X force row level security;

create policy x_select on public.X for select to authenticated
  using ( (select private.is_member(company_id)) );

-- جداول مرتبطة بفرع:
  using ( (select private.can_access_branch(company_id, branch_id)) );

-- جداول حساسة (الرواتب، التكلفة): شرط إذن إضافي
  using ( (select private.has_permission(company_id, 'hr.payroll.view')) );

-- لا سياسات insert/update/delete ⇒ الكتابة المباشرة ممنوعة
revoke insert, update, delete on public.X from anon, authenticated;
```

- `anon` لا يملك أي صلاحية على أي جدول.
- **التكلفة**: أعمدة التكلفة لا تُعرض للكاشير. بما أن RLS لا يعمل على مستوى العمود، تُفصل التكلفة في جداول مستقلة (`item_costs`، وأعمدة التكلفة في `stock_moves` تُقرأ عبر view محمي) **[قرار تقني]**، أو يُستخدم `revoke select (cost_column)` مع views للأدوار المخوّلة. القرار: جدول `item_costs` منفصل + view `v_stock_moves_costed` بـ `security_invoker = on` وشرط `has_permission('inventory.cost.view')`. **التنفيذ (T003 Task 3):** `stock_moves` بلا عمود تكلفة؛ تكلفة الحركة في جدول `stock_move_costs` (سياسته: `inventory.cost.view` + رؤية الحركة) والـ view تضمّهما؛ و`private.audit_strip` يحذف مفاتيح التكلفة من `audit.log`.

## 6. نمط RPC [قرار تقني]

```sql
create or replace function public.<module>_<entity>_<action>(p_company_id uuid, ..., p_payload jsonb default null)
returns jsonb            -- { id, number, status, warnings: [...] }
language plpgsql
security definer
set search_path = ''
as $$
declare v_member uuid;
begin
  v_member := private.authorize(p_company_id, '<permission>', p_branch_id);
  perform set_config('mizan.member_id', v_member::text, true);   -- للتدقيق
  -- ... المنطق، مع أقفال for update على الصفوف المعدّلة
  return jsonb_build_object(...);
end $$;
revoke execute on function ... from public, anon;
grant execute on function ... to authenticated;
```

- **الأخطاء**: `raise exception using errcode = 'P0001', message = '<CODE>', detail = <json>`؛ الواجهة تترجم `<CODE>` (مثل `PERIOD_CLOSED`, `INSUFFICIENT_PERMISSION`, `CREDIT_LIMIT_EXCEEDED`, `DOCUMENT_NOT_DRAFT`). القائمة الكاملة في TRD 03.
- **التواقيع**: لا تُغيّر بعد النشر؛ التغيير غير المتوافق ⇒ `_v2`.
- **المهلة**: `statement_timeout` محلي للدوال الثقيلة (التقارير 15 ثانية).
- **الترتيب لتفادي الجمود**: الأقفال على الأصناف بترتيب `item_id` تصاعدي دائماً.

## 7. التدقيق

```sql
audit.log (id bigint identity, company_id, occurred_at timestamptz default now(),
           user_id uuid, member_id uuid, branch_id uuid, terminal_id uuid,
           action text,              -- insert/update/delete/post/cancel/approve/login...
           table_name text, record_id uuid, document_number text,
           old_data jsonb, new_data jsonb, approved_by uuid, context jsonb)
```

- trigger عام `private.audit_trigger()` على كل جداول `public` (after insert/update/delete).
- RPCs تضيف أحداثاً دلالية (`post`, `approve`) مع `approved_by` من سياق `mizan.approver_id`.
- رموز الموافقة (`private.approval_tokens`) تحمل عمود `context jsonb` اختيارياً (Task AP): رمز مربوط بمستند `{type, id, reason?}` من `approval_request_v2`؛ وأحداث `approval_issued` / `approval_used` تسجّل السياق (معرّفات فقط) — انظر TRD 03 §2.
- لا صلاحيات تعديل/حذف لأي دور؛ القراءة عبر `audit_log_list(company, filters)` بإذن `audit.view`.
- فهرس `(company_id, occurred_at desc)` و`(record_id)`.

## 8. الترقيم

```sql
document_sequences (company_id, branch_id, doc_type, prefix, next_value bigint,
                    primary key (company_id, branch_id, doc_type))
```
- `private.next_number(company, branch, doc_type)` تستخدم `update ... returning` على الصف (قفل صفي) داخل معاملة الترحيل ⇒ بلا فجوات.
- نقطة البيع: الرقم يُنشأ على الجهاز `<terminal_code>-<seq>`؛ الجهاز يحفظ عدّاده؛ الخادم **لا يخزّن** `last_number` بل يحسبه عند `pos_bootstrap` (أعلى لاحقة رقمية لفواتير الجهاز المرحَّلة أو المنتظرة في مشكلة مرفوضة مفتوحة، 0 = لا شيء) فيكمل الجهاز الذي ضاع عدّاده بعدها (يأخذ الأكبر من المحلي والخادم)؛ والتكرار يمنعه الفهرس الفريد `(company_id, number)` على `sales_invoices`.

## 9. المال والعملات

- كل مستند: `currency text`, `exchange_rate numeric(20,8)` (1 لـ SDG)، والمبالغ بعملة المستند، وأعمدة `*_base` بالجنيه.
- **التقريب** [قرار تقني]: سطور المستندات تُقرّب لـ 2 خانة عشرية في عملة المستند؛ القيم الأساسية بالجنيه تُقرّب لـ 2؛ فرق التقريب في القيد يذهب لحساب «فروقات التقريب» إذا لم يتجاوز 1 جنيه، وإلا خطأ.
- دالة واحدة `private.round_money(numeric, scale)` (half-up)، ونفس المنطق في `src/lib/money` بالواجهة (مع اختبارات متطابقة).
- تحويل سعر الصنف الدولاري: `round_to_step(price_usd * rate, company.price_rounding_step)`.

## 10. الفترات المالية
```sql
fiscal_years (id, company_id, start_date, end_date, status)
fiscal_periods (id, company_id, fiscal_year_id, start_date, end_date, status ('open','closed'))
```
- `private.assert_period_open(company, date)`؛ دالة `private.first_open_date(company, date)` لفواتير POS المتأخرة (PRD 02 §4).

## 11. التخزين (Storage)
- Bucket خاص `attachments` بمسار `<company_id>/<table>/<record_id>/<file>`.
- سياسات storage: القراءة/الرفع للأعضاء حسب أول جزء من المسار؛ مرفقات الموظفين بإذن `hr.view`.
- Bucket `company-logos` قراءة عامة (الشعار يظهر في الروابط العامة).

## 12. الإضافات
`pgcrypto` (gen_random_uuid، crypt لرموز PIN)، `pg_stat_statements`، `pg_trgm` (البحث الجزئي في الأسماء)، `pgtap` (اختبارات فقط). **لا** `pg_cron` في البداية **[قرار تقني]**؛ حالات الاشتراك تُحسب عند الطلب من التواريخ.

> الالتزامات الإلزامية لـ RLS والفهارس وتحديد معدل الطلبات مجمّعة في **TRD 07**، وهي المرجع عند أي تعارض.
