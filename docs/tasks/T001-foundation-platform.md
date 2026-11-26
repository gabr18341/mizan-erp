# T001 — الأساس والمنصة: خطة التنفيذ

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** مشروع Next.js + Supabase قائم على الطبقات الأربع، فيه تسجيل وإنشاء شركة بفروعها ومخازنها، أعضاء بأدوار ونطاق فروع، أجهزة نقاط بيع، عزل كامل بـ RLS، تفويض داخل RPC، تدقيق، حدود طلبات، ولوحة إدارة اشتراكات.

**Architecture:** المنطق والتفويض في Postgres (RPC `security definer` تبدأ بـ `private.authorize`)، الجداول تحت RLS بلا كتابة مباشرة. Next.js مقسّم Presentation → Actions → Service → Repository، والمتصفح لا يتصل بـ Supabase مباشرة.

**Tech Stack:** Next.js (App Router, أحدث مستقر عند البدء، يُثبَّت رقمه في package.json)، TypeScript strict، Tailwind + shadcn/ui، next-intl، @supabase/ssr، zod، TanStack Query، pnpm، Supabase CLI، pgTAP، Vitest، Playwright، eslint-plugin-boundaries.

**Spec:** `docs/prd/00-overview.md`، `docs/prd/01-platform.md`، `docs/prd/08-design-ux.md`، `docs/trd/00`–`08`، `docs/database.md` §1، نظام التصميم «ميزان — نظام التصميم».

## Global Constraints

- لا `service_role` في أي كود أو بيئة للتطبيق؛ المفتاحان العامان فقط: `NEXT_PUBLIC_SUPABASE_URL`، `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`.
- المفتاح الأساسي `id uuid primary key default gen_random_uuid()`؛ `timestamptz` للأوقات؛ `text + check` للحالات؛ أسماء snake_case.
- كل جدول في `public`: `enable` و`force row level security`، سياسات `select ... to authenticated` فقط، و`revoke insert, update, delete ... from anon, authenticated`.
- كل دالة `security definer`: `set search_path = ''` وأسماء مؤهلة كاملة؛ دوال `private.*` بلا `execute` لـ `public, anon, authenticated` (عدا `check_request`، انظر Task 6).
- كل RPC كتابة: أول سطر `private.authorize(p_company_id, '<perm>', <branch>)`، ترشيح صريح بـ `company_id = p_company_id`، تعيد `jsonb`، أخطاء `raise exception using errcode='P0001', message='<CODE>'` من قائمة TRD 03 §1.
- لا تغيير لتوقيع RPC بعد دمجه؛ التغيير غير المتوافق `_v2`.
- كل مفتاح أجنبي مفهرس؛ `company_id` أول عمود في الفهارس المركّبة.
- الواجهة RTL، خصائص منطقية فقط (`ms-/me-/ps-/pe-`)، ألوان وخطوط من نظام التصميم (`paper, ground, ink, graphite, muted, rule, edge, nile, nile-link, tint, ice, gold, gold-ink, sand, danger, danger-tint, on-nile`)، Alexandria 450 للعناوين، IBM Plex Sans Arabic للنص، IBM Plex Mono للتسميات التقنية.
- الحالات: `companies.status in ('trial','active','past_due','read_only','suspended')`؛ التجربة 14 يوماً.
- المنطقة الزمنية الافتراضية `Africa/Khartoum`؛ العملة الأساسية `SDG` ثابتة.

## Review Focus

1. **دالة RPC `security definer` تنسى ترشيح `company_id`** فتقرأ/تكتب بيانات شركة أخرى رغم RLS → اختبار pgTAP في Task 4 يستدعي كل RPC بمعرّف شركة أخرى ويتوقع `NOT_A_MEMBER`.
2. **عضو موقوف أو مدعو لم يقبل** يحتفظ بجلسته → `authorize` ترفضه فوراً (Task 3).
3. **شركة انتهى اشتراكها أثناء جلسة مفتوحة** → أول كتابة ترفض بـ `SUBSCRIPTION_READ_ONLY`، والقراءة تستمر (Task 3).
4. **إنشاء شركتين بنفس الطلب مرتين** (نقر مزدوج على «إنشاء») → `onboarding_create_company` تقبل `p_request_id` وتعيد نفس الشركة (Task 7).
5. **نص عربي مع أرقام ورموز لاتينية** (`INV-KH-000123`، `SDG 85,000`) ينعكس ترتيبه → اختبار Playwright لقطة RTL في Task 11.

## بيئة التنفيذ (قرارات 2026-11-25)

- **قاعدة البيانات:** لا Docker ولا Supabase CLI محلياً. الاختبارات تعمل على مشروع Supabase التطويري `uejknzetftaujpseeqew` (Postgres 17، pgTAP 1.3.3) عبر أداة `execute_sql`، داخل معاملة تنتهي بـ `rollback` فلا يبقى منها أثر.
- **ملف اختبار = دوال:** كل ملف في `supabase/tests/` يعرّف دوال `tests.test_<file>_<case>() returns setof text` (تعيد `return next ok(...)`)، ولا ينفّذ شيئاً بنفسه. `_helpers.sql` يعرّف دوال المساعدة في مخطط `tests`.
- **مُجمِّع الاختبار:** `scripts/db-test-bundle.mjs` (Node بلا تبعيات) يكتب `supabase/.test-build/bundle.sql` = `begin;` + امتداد pgtap + migrations غير المطبّقة بعد (من `supabase/.applied`) + `_helpers.sql` + كل ملفات الاختبار + `select * from runtests('tests'::name, '<pattern>');` + `rollback;`. هكذا تُختبر الـ migration الجديدة قبل تطبيقها، وتُعاد كل الاختبارات السابقة معها.
- **تطبيق الـ migration:** بعد مراجعة المهمة النظيفة فقط، يطبّقها المنسّق بـ `apply_migration`، ثم يعيد تسمية الملف المحلي إلى رقم الإصدار البعيد ويضيفه إلى `supabase/.applied`. المنفّذ والمراجع لا يطبّقان شيئاً.
- **ترتيب المهام:** الشبكة مغلقة حالياً (لا npm). تُنفّذ المهام 2–9 أولاً. المهمة 1 تنقسم: **1أ** (الآن: `.gitignore`، `.env.example`، `supabase/config.toml` يدوياً، مُجمِّع الاختبار) و**1ب** (Next.js والأدوات، بعد تفعيل الشبكة، قبل المهمة 10).
- **تصحيحات على نص الخطة:**
  - فحص الثوابت 7: يُستثنى أيضاً `admin_*` (تتحقق من `platform_admins` بدل `authorize`).
  - Task 5: `document_sequences` مستثنى من trigger التدقيق (عدّاد يتغير مع كل مستند).
  - Task 6: `grant usage on schema private to anon, authenticated` ليستطيع PostgREST استدعاء `private.check_request`؛ تبقى `execute` مسحوبة من بقية دوال `private` و`private` خارج المخططات المكشوفة.
  - Task 8: الدعوة تُخزَّن `invite_token_hash` (sha256) و`invite_expires_at` في `company_members` (و`user_id` يقبل null حتى القبول)؛ الرمز الأصلي يُعاد مرة واحدة فقط.
  - Task 9: إذن جديد `terminals.manage` للأدوار `owner` و`branch_manager` (يُضاف في بيانات Task 2)؛ `terminal_approve/revoke` تستدعي `authorize(p_company_id, 'terminals.manage', <فرع الجهاز>)`.
  - Task 2 الخطوة 1: عينة الفحوص المكتوبة بـ `select is(...)` تُكتب بصيغة الدوال أعلاه.

---

## File Structure

```
supabase/
  config.toml
  migrations/
    20261201000001_platform_extensions_schemas.sql
    20261201000002_platform_core_tables.sql
    20261201000003_platform_authz.sql
    20261201000004_platform_rls.sql
    20261201000005_platform_audit.sql
    20261201000006_platform_rate_limit.sql
    20261201000007_platform_sequences.sql
    20261201000008_platform_rpc_onboarding.sql
    20261201000009_platform_rpc_members_branches.sql
    20261201000010_platform_rpc_terminals_admin.sql
  seed.sql
  tests/
    000_invariants.test.sql          # فحوص TRD 07 الآلية
    platform/authz.test.sql
    platform/isolation.test.sql
    platform/audit.test.sql
    platform/rate_limit.test.sql
    platform/onboarding.test.sql
    platform/members.test.sql
    platform/terminals_admin.test.sql
    _helpers.sql                     # tests.create_user(), tests.create_company_fixture()
src/
  app/(auth)/login/page.tsx, signup/page.tsx, invite/[token]/page.tsx
  app/onboarding/page.tsx
  app/(app)/[companyId]/layout.tsx, page.tsx
  app/(app)/[companyId]/settings/{branches,members,terminals}/page.tsx
  app/admin/page.tsx
  app/api/platform/.../route.ts
  features/platform/{actions.ts,service.ts,repository.ts,schemas.ts,components/*}
  lib/supabase/server.ts, lib/supabase/anon.ts
  lib/actions/result.ts             # ActionResult + toActionError
  lib/hooks/useActionMutation.ts
  lib/money/index.ts                 # (هيكل فقط هنا؛ يُملأ في T002)
  i18n/ar.json, en.json, request.ts
  components/ui/*                     # مكونات نظام التصميم (Button, Field, Card, …)
  styles/tokens.css
middleware.ts
eslint.config.mjs
e2e/platform.spec.ts
.github/workflows/ci.yml
```

---

### Task 1: هيكل المشروع والأدوات

**Files:**
- Create: `package.json`, `pnpm-lock.yaml`, `tsconfig.json`, `next.config.ts`, `eslint.config.mjs`, `vitest.config.ts`, `playwright.config.ts`, `.env.example`, `.gitignore`, `supabase/config.toml`
- Test: `src/lib/__tests__/smoke.test.ts`

**Interfaces:**
- Produces: scripts `pnpm dev | build | lint | typecheck | test | test:db | e2e`؛ اسم مشروع Supabase المحلي `mizan-erp`.

- [ ] **Step 1:** `pnpm create next-app@latest . --ts --app --tailwind --eslint --src-dir --import-alias "@/*" --use-pnpm` ثم ثبّت الإصدار الفعلي في `package.json` (بدون `^`).
- [ ] **Step 2:** أضف التبعيات: `@supabase/ssr @supabase/supabase-js zod @tanstack/react-query next-intl decimal.js` و dev: `vitest @playwright/test eslint-plugin-boundaries eslint-plugin-jsx-a11y supabase`.
- [ ] **Step 3:** `supabase init` ثم في `config.toml`: `project_id = "mizan-erp"`، `[db] major_version = 17`، `[api] max_rows = 1000`.
- [ ] **Step 4:** اكتب `src/lib/__tests__/smoke.test.ts`: `expect(1 + 1).toBe(2)` وشغّل `pnpm test` → PASS.
- [ ] **Step 5:** `.env.example` يحوي المتغيرين العامين فقط؛ `.gitignore` يشمل `.env*.local`.
- [ ] **Step 6:** `pnpm lint && pnpm typecheck && pnpm test` → كلها تنجح.
- [ ] **Step 7:** Commit: `chore(platform): scaffold next.js + supabase + tooling`.

### Task 2: المخططات والجداول الأساسية للمنصة

**Files:**
- Create: `supabase/migrations/20261201000001_platform_extensions_schemas.sql`, `…000002_platform_core_tables.sql`, `supabase/tests/_helpers.sql`, `supabase/tests/000_invariants.test.sql`

**Interfaces:**
- Produces (جداول، TRD 01 §3 و`database.md` §1): `companies, branches, warehouses(kind 'normal'|'transit'), pos_terminals, company_members, member_branches, roles, role_permissions, company_role_overrides, platform_admins, profiles, plans, subscription_events`؛ مخططات `private`، `audit`؛ امتدادات `pgcrypto, pg_trgm, pg_stat_statements`.
- Produces (بيانات ثابتة في migration): الأدوار `owner, branch_manager, cashier, storekeeper, accountant, external_accountant, hr` وأذوناتها؛ قائمة الأذونات من TRD 03 (مثل `settings.manage, members.manage, pos.use, rates.manage, audit.view, sales.invoice.post, inventory.cost.view, reports.profit.view, hr.payroll.view …`).
- Produces (اختبار): `tests.create_user(email text) returns uuid`، `tests.create_company_fixture(owner uuid, branches int default 2) returns uuid`، `tests.as_user(uuid)` (يضبط `request.jwt.claims` و`role authenticated`).

- [ ] **Step 1: اكتب فحوص الثوابت** في `000_invariants.test.sql`:
```sql
-- 1: كل جدول public عليه RLS مفعّل وforced
select is((select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname='public' and c.relkind='r' and not (c.relrowsecurity and c.relforcerowsecurity)), 0::bigint, 'RLS on+forced everywhere');
-- 2: لا سياسة لـ public/anon
select is((select count(*) from pg_policies where schemaname='public' and roles && array['public','anon']::name[]), 0::bigint, 'no anon policies');
-- 3: كل مفتاح أجنبي مفهرس (استعلام إرشادات Supabase schema-foreign-key-indexes)
-- 4: كل جدول أعمال فيه company_id له فهرس يبدأ به
-- 5: كل security definer في public/private لها search_path محدد (proconfig)
-- 6: لا view بدون security_invoker
-- 7: كل security definer في public تحتوي 'private.authorize(' عدا القائمة: public_document_view, onboarding_create_company, member_accept_invite, member_set_pin
```
- [ ] **Step 2:** `supabase db reset && supabase test db` → تفشل (الجداول غير موجودة، والفحوص 3–4 تحتاج جداول).
- [ ] **Step 3:** اكتب migration 0001 (الامتدادات، المخططات، `revoke all on schema private, audit from public, anon, authenticated`).
- [ ] **Step 4:** اكتب migration 0002 بالجداول والقيود الفريدة (`unique(company_id, code)` للفروع والمخازن والأجهزة) والفهارس، وبيانات الأدوار والأذونات.
- [ ] **Step 5:** اكتب `_helpers.sql` (يُحمَّل في الاختبارات فقط، مخطط `tests`).
- [ ] **Step 6:** `supabase db reset && supabase test db` → تنجح الفحوص 3–6 (الجداول بلا RLS بعد تفشل في 1: متوقع حتى Task 4).
- [ ] **Step 7:** Commit: `feat(platform): core tenancy tables, roles and permissions`.

### Task 3: دوال التفويض

**Files:**
- Create: `supabase/migrations/…000003_platform_authz.sql`, `supabase/tests/platform/authz.test.sql`

**Interfaces:**
- Produces:
  - `private.is_member(p_company uuid) returns boolean` — stable
  - `private.can_access_branch(p_company uuid, p_branch uuid) returns boolean` — stable
  - `private.has_permission(p_company uuid, p_perm text) returns boolean` — stable؛ الدور + `company_role_overrides`
  - `private.company_write_allowed(p_company uuid) returns boolean` — `status in ('trial','active','past_due')` وتاريخ التجربة/الاشتراك لم ينتهِ بعد مهلة 3 أيام
  - `private.authorize(p_company uuid, p_perm text, p_branch uuid default null, p_write boolean default true) returns uuid` — تعيد `member_id` أو ترمي بالترتيب: `NOT_AUTHENTICATED`, `NOT_A_MEMBER`, `INSUFFICIENT_PERMISSION`, `BRANCH_OUT_OF_SCOPE`, `SUBSCRIPTION_READ_ONLY`
  - `private.verify_approval(p_company uuid, p_approval jsonb, p_perm text) returns uuid` — يتحقق من `{approver_member_id, pin}` بـ `crypt`؛ 5 محاولات خاطئة ⇒ قفل 5 دقائق (`company_members.pin_failed_count, pin_locked_until`)؛ يرمي `INVALID_APPROVER`

- [ ] **Step 1: اختبارات** في `authz.test.sql` (كل واحد `throws_ok` أو `is`):
  - مستخدم بلا جلسة ⇒ `NOT_AUTHENTICATED`
  - مستخدم من شركة B يستدعي authorize لشركة A ⇒ `NOT_A_MEMBER`
  - عضو `status='suspended'` ⇒ `NOT_A_MEMBER`
  - كاشير يطلب `settings.manage` ⇒ `INSUFFICIENT_PERMISSION`
  - كاشير فرع 1 يطلب فرع 2 ⇒ `BRANCH_OUT_OF_SCOPE`
  - `company_role_overrides(granted=false)` على `pos.price.override` للكاشير ⇒ `INSUFFICIENT_PERMISSION`
  - شركة `trial_ends_at = now() - interval '4 days'` ⇒ كتابة: `SUBSCRIPTION_READ_ONLY`؛ `p_write=false`: يعيد member_id
  - `verify_approval` بـ PIN خاطئ 5 مرات ثم صحيح ⇒ السادسة `INVALID_APPROVER` (مقفل)
- [ ] **Step 2:** `supabase test db` → FAIL (الدوال غير موجودة).
- [ ] **Step 3:** نفّذ الدوال في migration 0003 (أضف `pin_failed_count int default 0, pin_locked_until timestamptz` إلى `company_members` في نفس الملف).
- [ ] **Step 4:** `supabase test db` → PASS لـ authz.
- [ ] **Step 5:** Commit: `feat(platform): authorization functions`.

### Task 4: سياسات RLS والعزل

**Files:**
- Create: `supabase/migrations/…000004_platform_rls.sql`, `supabase/tests/platform/isolation.test.sql`

**Interfaces:**
- Consumes: دوال Task 3.
- Produces: سياسة `select` واحدة لكل جدول منصة: `companies` (عضو)، `branches/warehouses/pos_terminals` (`can_access_branch`)، `company_members` (عضو؛ `pin_hash` يُسحب من العرض بـ `revoke select (pin_hash, pin_failed_count, pin_locked_until)`)، `profiles` (المستخدم نفسه)، `plans` (أي `authenticated`)، `subscription_events` (`settings.manage`)، `roles/role_permissions` (أي `authenticated`)، `platform_admins` (لا شيء).

- [ ] **Step 1: اختبارات** `isolation.test.sql`: لشركتين A وB بمستخدمين، لكل جدول: `select count(*)` كمستخدم A لا يرى صفوف B؛ كـ `anon` = 0؛ `insert` و`update` و`delete` مباشرة كـ `authenticated` ⇒ `throws_ok '42501'`؛ كاشير فرع 1 لا يرى `pos_terminals` فرع 2؛ `select pin_hash from company_members` ⇒ `42501`.
- [ ] **Step 2:** `supabase test db` → FAIL.
- [ ] **Step 3:** اكتب migration 0004.
- [ ] **Step 4:** `supabase test db` → PASS، ويمر الفحص 1 في `000_invariants`.
- [ ] **Step 5:** Commit: `feat(platform): rls policies and isolation tests`.

### Task 5: سجل التدقيق

**Files:**
- Create: `supabase/migrations/…000005_platform_audit.sql`, `supabase/tests/platform/audit.test.sql`

**Interfaces:**
- Produces: `audit.log` (أعمدة `database.md` §1)؛ `private.audit_trigger()` (after insert/update/delete، يقرأ `auth.uid()` و`current_setting('mizan.member_id', true)` و`mizan.approver_id` و`mizan.terminal_id`)؛ `private.audit_event(p_company uuid, p_action text, p_table text, p_record uuid, p_number text, p_data jsonb)`؛ `public.audit_log_list(p_company_id uuid, p_filters jsonb) returns jsonb` بإذن `audit.view`، keyset على `(occurred_at, id)`.
- قاعدة: كل migration لاحقة تُنشئ جدولاً تربطه بـ `audit_trigger` (فحص 8 يُضاف لـ `000_invariants`: كل جدول public عليه trigger التدقيق، عدا قائمة صريحة للجداول المرجعية الثابتة `roles, role_permissions, plans`).

- [ ] **Step 1: اختبارات:** تحديث فرع ⇒ سطر في `audit.log` فيه `old_data.name_ar` و`new_data.name_ar` و`user_id`؛ `update/delete` على `audit.log` كأي دور تطبيق ⇒ `42501`؛ `audit_log_list` لكاشير ⇒ `INSUFFICIENT_PERMISSION`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS.
- [ ] **Step 5:** Commit: `feat(platform): audit log`.

### Task 6: حدود الطلبات

**Files:**
- Create: `supabase/migrations/…000006_platform_rate_limit.sql`, `supabase/tests/platform/rate_limit.test.sql`

**Interfaces:**
- Produces (TRD 07 §1.2–1.3): `private.rate_hits` (unlogged، نافذة منزلقة، قرار 2026-11-26)، `private.rate_limit_rules(scope text, key_type text, max_hits int, window_seconds int)` بالقيم: `rpc:*` 120/60s لكل user؛ `rpc:pos_sync` 30/60s لكل terminal؛ `rpc:pos_bootstrap` 6/3600s؛ `rpc:report_*` 30/60s؛ `rpc:import_*_apply` 10/3600s لكل company؛ `rpc:member_invite` 30/3600s لكل company؛ `rpc:public_document_view` 120/60s لكل token؛ `rpc:member_set_pin` 5/3600s؛ `rpc:exchange_rate_set` 60/3600s لكل company.
- Produces: `private.check_request() returns void` — POST فقط؛ يرفض `content-length > 2097152`؛ عند التجاوز `raise sqlstate 'PT429' using message='RATE_LIMITED', detail=json_build_object('retry_after', n)::text`؛ `grant execute ... to anon, authenticated`؛ `alter role authenticator set pgrst.db_pre_request = 'private.check_request'`.
- Produces: `private.hit(p_key text, p_max int, p_window int)` — تُستدعى داخل RPCs ذات الحد الخاص (الشركة/الجهاز/الرمز).
- يضاف لـ `000_invariants`: استثناء `check_request` من فحص `execute` على private.

- [ ] **Step 1: اختبارات:** 120 استدعاء لـ `private.hit('u:A',120,60)` تمر و121 ⇒ `PT429`؛ مفتاح مستخدم آخر لا يتأثر؛ نافذة جديدة (بتعديل `window_start` في الاختبار) تُصفّر العدّ؛ `check_request` مع `request.method='GET'` لا يعدّ.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS.
- [ ] **Step 5:** Commit: `feat(platform): request rate limiting`.

### Task 7: الترقيم وإنشاء الشركة

**Files:**
- Create: `…000007_platform_sequences.sql`, `…000008_platform_rpc_onboarding.sql`, `supabase/tests/platform/onboarding.test.sql`

**Interfaces:**
- Produces: `document_sequences` + `private.next_number(p_company uuid, p_branch uuid, p_doc_type text) returns text` (`update … returning` ⇒ `<prefix>-<branch_code>-<000123>`).
- Produces: `public.onboarding_create_company(p_payload jsonb) returns jsonb` — payload `{request_id uuid, name, activity_type, branch_name, usd_rate numeric|null, tax_enabled bool}`؛ ينشئ: الشركة (`trial`, `trial_ends_at = now()+14 days`, `max_branches=3` (قرار المالك 2026-11-27))، الفرع الرئيسي `code='MAIN'`، المخزن الرئيسي + المخزن الانتقالي (`kind='transit'`)، العضوية `owner` (`all_branches=true`)، تحديث `profiles.last_company_id`؛ يعيد `{company_id, branch_id}`. `request_id` مكرر لنفس المستخدم ⇒ يعيد نفس النتيجة. (T002 يضيف داخلها دليل الحسابات والفترات وسعر الصرف بنفس التوقيع؛ T003 قائمة الأسعار؛ T004 العميل النقدي.)

- [ ] **Step 1: اختبارات:** `next_number` 100 مرة متتالية بلا فجوة ولا تكرار؛ onboarding ينشئ صفاً واحداً في كل من companies/branches/company_members ومخزنين؛ نفس `request_id` مرتين ⇒ نفس `company_id` وعدد الشركات 1؛ مستخدم بلا جلسة ⇒ `NOT_AUTHENTICATED`؛ اسم فارغ ⇒ `VALIDATION_FAILED`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS.
- [ ] **Step 5:** Commit: `feat(platform): numbering and company onboarding`.

### Task 8: الفروع والأعضاء والإعدادات (RPC)

**Files:**
- Create: `…000009_platform_rpc_members_branches.sql`, `supabase/tests/platform/members.test.sql`

**Interfaces:**
- Produces (TRD 03 §3):
  - `company_update_settings(p_company_id uuid, p_settings jsonb)` — `settings.manage`؛ مفاتيح مسموحة فقط: `hidden_modules, price_rounding_step, invoice_footer, print_lang, logo_path`
  - `branch_upsert(p_company_id uuid, p_branch jsonb)` — `settings.manage`؛ فرع جديد يتجاوز `max_branches` ⇒ `VALIDATION_FAILED` بـ `{field:'max_branches'}`؛ ينشئ مخزنه الافتراضي
  - `warehouse_upsert(p_company_id uuid, p_warehouse jsonb)` — `settings.manage`
  - `member_invite(p_company_id uuid, p_email text, p_role text, p_branch_ids uuid[])` — `members.manage`؛ ينشئ عضواً `invited` مع `invite_token` (32 بايت base64url) وانتهاء 7 أيام؛ حد `private.hit('c:'||company||':invite', 30, 3600)`
  - `member_accept_invite(p_token text)` — المستخدم المسجّل الذي بريده يطابق `invited_email`
  - `member_update(p_company_id uuid, p_member_id uuid, p_patch jsonb)`، `member_suspend(p_company_id uuid, p_member_id uuid)` — لا يمكن إيقاف آخر `owner`
  - `member_set_pin(p_company_id uuid, p_pin text)` — 4–6 أرقام، `crypt(pin, gen_salt('bf', 10))`
  - `role_override_set(p_company_id uuid, p_role text, p_permission text, p_granted boolean)` — owner فقط؛ مسموح فقط لـ `pos.price.override, sales.discount.approve, inventory.cost.view`

- [ ] **Step 1: اختبارات:** الحد الأقصى للفروع؛ دعوة ثم قبول بمستخدم بريده مختلف ⇒ `NOT_FOUND`؛ قبول صحيح ⇒ `status='active'`؛ دعوة منتهية ⇒ `NOT_FOUND`؛ إيقاف آخر مالك ⇒ `VALIDATION_FAILED`؛ PIN `"12a4"` ⇒ `VALIDATION_FAILED`؛ `role_override_set` على `settings.manage` ⇒ `VALIDATION_FAILED`؛ كل RPC أعلاه بمعرّف شركة أخرى ⇒ `NOT_A_MEMBER` (Review Focus 1)؛ كل كتابة تنتج سطر `audit.log`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS.
- [ ] **Step 5:** Commit: `feat(platform): branches, members and settings rpcs`.

### Task 9: الأجهزة ولوحة المنصة

**Files:**
- Create: `…000010_platform_rpc_terminals_admin.sql`, `supabase/tests/platform/terminals_admin.test.sql`

**Interfaces:**
- Produces: `terminal_register(p_company_id uuid, p_branch_id uuid, p_fingerprint text, p_name text)` (`pos.use`؛ `code` = كود الفرع + رقم تسلسلي، مثل `MAIN1`)، `terminal_approve`, `terminal_revoke` (`settings.manage` أو `branch_manager` للفرع).
- Produces: `admin_company_list(p_filters jsonb)`, `admin_subscription_activate(p_company_id uuid, p_plan_code text, p_months int, p_payment_note text)`, `admin_subscription_extend(...)`, `admin_company_suspend(p_company_id uuid, p_reason text)` — شرطها `exists(platform_admins where user_id = auth.uid())`، وإلا `INSUFFICIENT_PERMISSION`؛ تعيد بيانات الاشتراك فقط (لا أرقام مالية).

- [ ] **Step 1: اختبارات:** كاشير يسجّل جهازاً ⇒ `pending`؛ مدير فرع آخر يعتمده ⇒ `BRANCH_OUT_OF_SCOPE`؛ مالك يعتمده ⇒ `active`؛ مستخدم عادي يستدعي `admin_company_list` ⇒ `INSUFFICIENT_PERMISSION`؛ مدير منصة يفعّل اشتراكاً ⇒ `status='active'` و`subscription_ends_at` بعد N أشهر وسطر `subscription_events`.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** PASS، و`000_invariants` كله PASS.
- [ ] **Step 5:** Commit: `feat(platform): pos terminals and platform admin rpcs`.

### Task 10: الطبقات في Next.js والمصادقة

**Files:**
- Create: `src/lib/supabase/server.ts`, `src/lib/supabase/anon.ts`, `src/lib/actions/result.ts`, `src/lib/hooks/useActionMutation.ts`, `src/features/platform/{repository.ts,service.ts,actions.ts,schemas.ts}`, `middleware.ts`, `eslint.config.mjs` (boundaries), `src/types/database.ts` (مولّد)
- Test: `src/lib/actions/__tests__/result.test.ts`, `src/features/platform/__tests__/service.test.ts`, `src/features/platform/__tests__/actions.test.ts`

**Interfaces:**
- Produces:
  - `createServerClient(): SupabaseClient<Database>` (cookies، جلسة المستخدم)؛ `createAnonClient()` للروابط العامة فقط.
  - `type ActionResult<T> = { ok: true; data: T; warnings: Warning[] } | { ok: false; code: ErrorCode; detail?: unknown }`؛ `type ErrorCode` = اتحاد رموز TRD 03 §1.
  - `toActionError(e: PostgrestError | AuthError): { code: ErrorCode; detail?: unknown }` — يقرأ `message` كرمز، و`PT429`/HTTP 429 ⇒ `RATE_LIMITED`، وغير المعروف ⇒ `UNKNOWN`.
  - `platformRepo`: دالة لكل RPC من Tasks 7–9 بنفس الاسم camelCase (`onboardingCreateCompany(payload)` …).
  - `platformService.createCompany(input)`, `inviteMember`, `acceptInvite`, `upsertBranch`, … — يستقبل repo معاملاً: `makePlatformService(repo: PlatformRepo)`.
  - Server Actions: `createCompanyAction`, `inviteMemberAction`, `acceptInviteAction`, `upsertBranchAction`, `updateMemberAction`, `suspendMemberAction`, `setPinAction`, `approveTerminalAction` — كلها `(input) => Promise<ActionResult<…>>`، تحقق zod أولاً.
  - `useActionMutation(action, { invalidate?: QueryKey[] })`.
  - ESLint boundaries بالجدول في TRD 08 §3.

- [ ] **Step 1: اختبارات Vitest:**
  - `toActionError({message:'NOT_A_MEMBER'})` ⇒ `{code:'NOT_A_MEMBER'}`؛ `{code:'PT429', details:'{"retry_after":12}'}` ⇒ `{code:'RATE_LIMITED', detail:{retry_after:12}}`؛ رسالة مجهولة ⇒ `UNKNOWN`.
  - `makePlatformService(fakeRepo).createCompany({name:''})` لا يستدعي repo ويعيد `VALIDATION_FAILED` (zod في Action، الخدمة تثق بالمدخل؛ الاختبار على الـ Action).
  - `createCompanyAction` بدون جلسة ⇒ `{ok:false, code:'NOT_AUTHENTICATED'}`.
  - ملف في `src/app` يستورد `features/*/repository` ⇒ `pnpm lint` يفشل (اختبار lint في CI بملف fixture).
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ؛ `supabase gen types typescript --local > src/types/database.ts` → **Step 4:** PASS.
- [ ] **Step 5:** Commit: `feat(platform): layered app skeleton, auth session, action results`.

### Task 11: الواجهة: نظام التصميم، المصادقة، الإعداد، الإعدادات، الإدارة

**Files:**
- Create: `src/styles/tokens.css`, `src/app/fonts/*` (Alexandria، IBM Plex Sans Arabic 400/500/600، IBM Plex Mono 500 بصيغة woff2 مستضافة)، `src/components/ui/{Button,Field,Card,Eyebrow,Amount,StatusBadge,Banner,SideNav,BottomNav}.tsx`، `src/i18n/{ar.json,en.json,request.ts}`، صفحات `login, signup, invite/[token], onboarding, (app)/[companyId]/layout + page, settings/{branches,members,terminals}, admin`
- Test: `e2e/platform.spec.ts`

**Interfaces:**
- Consumes: Actions وService من Task 10.
- Produces: `AppShell` (SideNav على الكمبيوتر، BottomNav على الموبايل، مبدّل الشركة والفرع)، `useAudience(): 'merchant' | 'accountant'`، صفحة لوحة فارغة بعنوان «صباح الخير» (تُملأ في T004).
- قيم نظام التصميم: كما في «ميزان — نظام التصميم» (`tokens.json` و`bundle.css` تُنقل إلى `tokens.css` ومكونات React بنفس الأصناف `mz-*` أو ما يعادلها في Tailwind).

- [ ] **Step 1: اختبارات Playwright:**
  - تسجيل ⇒ إنشاء شركة «بقالة الأمل» ⇒ الوصول إلى `/<companyId>` ورؤية «صباح الخير».
  - النقر المزدوج على «إنشاء الشركة» ⇒ شركة واحدة فقط في قائمة الشركات (Review Focus 4).
  - المالك يدعو كاشيراً لفرع واحد ⇒ الكاشير يقبل ⇒ لا يرى رابط «الإعدادات» ولا الفرع الآخر في المبدّل.
  - المستخدم A يفتح `/<companyId of B>` ⇒ صفحة «لا تملك صلاحية» دون بيانات.
  - لقطة RTL: سطر `INV-KH-000123 · SDG 85,000` يظهر بترتيبه الصحيح (Review Focus 5).
  - الصفحة كلها `dir="rtl"`، وفحص `jsx-a11y` نظيف.
- [ ] **Step 2:** FAIL → **Step 3:** نفّذ → **Step 4:** `pnpm e2e` PASS؛ لقطات موبايل (390px) وكمبيوتر (1280px) تُرفق للمراجعة.
- [ ] **Step 5:** Commit: `feat(platform): design system, auth, onboarding, settings and admin ui`.

### Task 12: CI والتسليم

**Files:**
- Create: `.github/workflows/ci.yml`, `scripts/check-rpc-signatures.ts`, `scripts/rpc-signatures.json` (اللقطة الأولى)

**Interfaces:**
- Produces: وظائف CI من TRD 06 §4: `lint-typecheck`, `unit`, `db` (يشمل `000_invariants`)، `types-drift`, `rpc-signatures`, `e2e`, `bundle-size` (صفحات التاجر < 200KB JS مضغوط).
- `check-rpc-signatures.ts`: يقرأ `pg_proc` لدوال `public` ويقارن بـ `rpc-signatures.json`؛ توقيع موجود تغيّر أو حُذف ⇒ exit 1؛ دالة جديدة ⇒ تُضاف للقطة.

- [ ] **Step 1:** غيّر توقيع `branch_upsert` مؤقتاً محلياً ⇒ `pnpm tsx scripts/check-rpc-signatures.ts` يفشل؛ أعده ⇒ ينجح.
- [ ] **Step 2:** شغّل كل الوظائف محلياً: `pnpm lint && pnpm typecheck && pnpm test && supabase test db && pnpm e2e` → PASS.
- [ ] **Step 3:** `graphify update .`
- [ ] **Step 4:** Commit: `ci: pipeline with db invariants, rpc signatures and bundle budget`.
- [ ] **Step 5: بموافقة المالك فقط:** دفع الفرع `feat/platform-foundation` وفتح PR بلقطات الواجهة ونتائج الاختبارات. لا `db push` للإنتاج في T001 إلا بطلب صريح.

---

## معيار قبول المرحلة

كل معايير PRD 01 §12 مغطاة باختبارات خضراء: العزل بين الشركات، عدم رؤية الكاشير لفرع آخر، رفض الكتابة في وضع القراءة فقط، وسطر تدقيق لكل RPC كتابة.
