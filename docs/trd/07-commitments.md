# TRD 07 — الالتزامات التقنية: تحديد المعدل، RLS، الفهارس

> هذه التزامات **إلزامية** لكل migration ولكل Pull Request؛ أي مخالفة تُفشل CI أو تمنع النشر. **[قرار تقني]** = رقم أو تفصيل قابل للضبط بعد المراجعة.

---

## 1. تحديد معدل الطلبات (Rate Limiting)

### 1.1 لماذا وأين
بعد اعتماد الطبقات الأربع (TRD 08)، كل طلبات المتصفح تمر عبر Actions على Vercel، ثم تصل إلى Supabase بجلسة المستخدم (JWT). لذلك يرى Supabase عنوان IP خادم Vercel لا الزائر: **الحد لكل IP يطبّقه Vercel Firewall**، و**الحد لكل مستخدم/جهاز/شركة تطبّقه قاعدة البيانات** (من `auth.uid()` ومعاملات الطلب). يُطبَّق التحديد في ثلاث طبقات:

| الطبقة | ما تحميه | الأداة |
|---|---|---|
| 1. Supabase Auth | الدخول، التسجيل، استعادة كلمة المرور، الدعوات | حدود Auth المدمجة (تُضبط من لوحة Supabase) + CAPTCHA على التسجيل **[قرار تقني]** |
| 2. قاعدة البيانات | كل استدعاءات RPC عبر Data API | دالة `db_pre_request` + حدود داخل RPCs الحساسة |
| 3. Vercel | كل الطلبات لكل IP: الصفحات، Server Actions، Route Handlers | Vercel Firewall (قواعد rate limit لكل IP) |

### 1.2 الطبقة 2: دالة ما قبل الطلب
- دالة `private.check_request()` تُسجَّل بـ `alter role authenticator set pgrst.db_pre_request = 'private.check_request'` الدالة تعمل بعد تبديل الدور، فتُمنح `execute` لدورَي `anon` و`authenticated`، وهي `security definer` لتكتب في جدول العدّ. ولأن مخطط `private` غير مكشوف للـ Data API، لا يمكن استدعاؤها مباشرة من الواجهة.
- تعمل على كل طلب، لكنها **تعدّ طلبات الكتابة واستدعاءات RPC فقط** (`request.method = 'POST'`)، لأن طلبات القراءة (GET) تعمل في معاملة للقراءة فقط ولا تقبل الكتابة في جدول العدّ. القراءات محمية بالطبقات في §1.5.
- كل RPCs النظام تُستدعى عبر POST (الافتراضي في `supabase.rpc`)، فكل الكتابة والتقارير مغطاة.
- المفتاح: `auth.uid()` للمستخدم المسجّل. الطلبات المجهولة (الرابط العام فقط) تُحدّ لكل **رمز** في قاعدة البيانات، ولكل IP في Vercel Firewall.
- التخزين (قرار 2026-11-26): جدول **unlogged** إضافي فقط `private.rate_hits(key text, hit_at timestamptz)` بفهرس `(key, hit_at)` ونافذة منزلقة؛ كل طلب يضيف صفاً ثم يُعدّ ما في النافذة، بلا أقفال صفوف (التحديث عبر `on conflict` كان يجعل طلبات المستخدم المتزامنة تنتظر بعضها حتى نهاية المعاملة). تجاوز بسيط تحت التزامن مقبول. يُنظَّف ما هو أقدم من ساعة باحتمال 1% بدفعة ≤1000 صف (`skip locked`) (لا `pg_cron`). النوافذ بين 1 و3600 ثانية.
- `check_request` لا يعدّ: طلبات GET/HEAD، المعاملات للقراءة فقط (PostgREST يشغّل POST لدوال STABLE/IMMUTABLE للقراءة فقط ⇒ **الدوال ذات الحد الخاص تكون VOLATILE**، فحص الثوابت 13)، `service_role`، والطلبات المجهولة (حمايتها حد لكل رمز داخل `public_document_view` + Vercel لكل IP).
- عند التجاوز: `raise sqlstate 'PT429' using message = 'RATE_LIMITED', detail = json_build_object('retry_after', <ثوانٍ>)` ⇒ PostgREST يعيد HTTP 429.

### 1.3 الحدود الافتراضية [قرار تقني]

| النطاق | الحد | ملاحظة |
|---|---|---|
| مستخدم مسجّل — كل RPC | 120 طلب/دقيقة | يكفي الاستخدام البشري بهامش واسع |
| `pos_sync` لكل جهاز | 30 طلب/دقيقة | كل طلب حتى 50 مستنداً ⇒ 1,500 مستند/دقيقة عند عودة الشبكة |
| `pos_bootstrap` لكل جهاز | 6/ساعة | |
| `report_*` لكل مستخدم | 30/دقيقة | التقارير أثقل |
| `import_*_apply` لكل شركة | 10/ساعة | |
| `member_invite` لكل شركة | 30/ساعة | يمنع إساءة إرسال الدعوات |
| `member_invite` و`member_invite_reissue` لكل **مستخدم** في كل شركاته | 30/ساعة و100/يوم | T010؛ `private.invite_quota` يعدّ `private.member_invite_tokens`، والرفض `RATE_LIMITED` بسبب `invites_hour`/`invites_day` |
| `public_document_view` (anon) لكل رمز | 120/دقيقة | الحد لكل IP في Vercel Firewall (§1.6) |
| `member_invite_preview` (anon والمسجّل) لكل رابط صادر | 3000/دقيقة من الجميع معاً | T010؛ يحدّ ما يُكتب من صفوف. لا تمييز بالعنوان: التطبيق يقرأ عن الجميع من عنوان خادمه، وما يقوله المتصل عن نفسه لا يُصدَّق. الرمز غير المعروف لا يُكتب عنه شيء |
| رسائل الدعوة لكل **بريد مدعو** | 5/يوم، تُحسب قبل إرسالها وتبقى، ولا يُحسب من داعٍ آخر أكثر من 2 | T010؛ `private.invite_mail_capped`: `member_invite_mail_mark` بلا نتيجة يحسبها أو يرفضها، والدعوة تصدر برابطها؛ وإعادة إصدار دعوة مفتوحة تُرفض `RATE_LIMITED` `recipient_day` |
| جلسة أُغلقت، لحساب قبل دعوة خلال 7 أيام | تُرفض كل طلباته | T010؛ `private.session_live`: من `private.check_request` لكل طلب (`NOT_AUTHENTICATED`، 401)، ومن السياسة المقيِّدة `live_session` على `storage.objects` لكل ملف |
| بعد الانضمام بربع ساعة | كلمة مرور لا تترك جلسة، وتغيير البريد أو الهاتف: مرفوضة | T010؛ مشغّلا `mz_password_of_live_session` و`mz_joined_address_stays` على `auth.users`: طلب بدأ قبل الانضمام ووصل بعده |
| كلمة مرور جديدة، لأي حساب | تنهي كل دخول بدأ من رسالة ولم يكتمل | T010؛ `private.note_password_set` يحذف صفوف الحساب من `auth.flow_state` |
| الكلمات على الحساب (`raw_user_meta_data`) واسم خطوة التحقق | الاسم 512 بايت، والعلامات نعم أو لا، والباقي معاً 1,024؛ واسم الخطوة 100، وعشر خطوات للحساب | T010؛ `mz_metadata_limit` و`mz_factor_name_limit`: تدخل الجلسة، والطويل منها يمنع كل صفحة (431) |
| الانضمام بدعوة | رمز عمره أقل من ساعة، وكلمة مرور بعده، وجلسة واحدة | T010؛ `private.require_mailbox_proof` في البابين |
| أي RPC أخرى لدور `anon` | ممنوعة | `anon` لا يملك `execute` إلا على `public_document_view` و`member_invite_preview` (اختبار `t10_09`) |
| موافقة PIN (`verify_approval`) لكل مشرف | 5 محاولات خاطئة ⇒ قفل 5 دقائق | تُسجّل في التدقيق |
| `approval_request` (إرث، بلا سياق) لكل مستخدم | 20/دقيقة | `rpc:approval_request` |
| `approval_request_v2` (بسياق المستند) لكل مستخدم | 20/دقيقة | `rpc:approval_request_v2`، حدّ مستقل عن الإرث؛ العدّاد والقفل الخاصان بالـ PIN مشتركان بينهما |
| `item_prices_bulk_update` لكل شركة | 20/ساعة | يُحسب بعد الفحص وإعادة الرد بمفتاح الطلب |
| `member_set_pin` لكل مستخدم | 5/ساعة | |
| `exchange_rate_set` لكل شركة | 60/ساعة | |

- الحدود في جدول إعداد `private.rate_limit_rules(scope, key_type, limit, window_seconds)`، تُعدّل بـ migration.
- الحدود الخاصة (PIN، الدعوات) تُطبّق **داخل** الـ RPC نفسها أيضاً، لأنها تعتمد على معاملات الطلب لا على المستخدم فقط.

### 1.4 سلوك الواجهة
- `useActionMutation` (TRD 05 §2) يعالج `RATE_LIMITED`: رسالة «محاولات كثيرة، حاول بعد X ثانية»، ولا يعيد المحاولة تلقائياً للطلبات البشرية.
- طابور نقطة البيع يحترم `retry_after` ضمن التأخير الأسي (TRD 04 §5)، ولا يُعتبر الرفض بسبب المعدل فشلاً للمستند.

### 1.5 حماية القراءات
- **حد الصفوف**: ضبط «Max rows» في Data API على 1,000؛ القوائم بترقيم keyset.
- **مهلة الاستعلام**: `alter role authenticated set statement_timeout = '8s'` و`anon` على `3s` **[قرار تقني]**؛ دوال التقارير ترفعها محلياً حتى 15 ثانية.
- **حجم الطلب**: رفض حمولات RPC أكبر من 2MB داخل `check_request` (من `content-length`).

### 1.6 الطبقة 3: Vercel Firewall
- هي خط الدفاع الأول لكل IP، لأن كل الطلبات تمر بها: `/login` و`/signup`: 10/دقيقة؛ `/share/*`: 30/دقيقة؛ `/api/*` (Route Handlers): 300/دقيقة؛ Server Actions (طلبات POST للصفحات): 300/دقيقة **[قرار تقني]**.
- صفحة `/share/[token]` تُعرض من الخادم عبر Service ← Repository بعميل `anon` (TRD 08 §4).

### 1.7 الاختبار
- pgTAP: تجاوز الحد يعيد `PT429`؛ النافذة تُعاد ضبطها؛ مستخدم لا يؤثر على آخر؛ PIN يُقفل بعد 5 محاولات.
- Playwright: نقطة البيع تتعامل مع 429 أثناء المزامنة دون فقد أو تكرار.

---

## 2. أمان مستوى الصف (RLS)

### 2.1 الالتزامات
1. **كل جدول في `public` عليه RLS مفعّل و`force`**، دون استثناء، بما فيها الجداول المرجعية للشركة (الوحدات، التصنيفات، الضرائب...).
2. **السياسات لدور `authenticated` فقط** (`to authenticated`)؛ لا سياسة لدور `anon` على أي جدول.
3. **لا سياسات كتابة** (insert/update/delete) على جداول الأعمال؛ مع `revoke insert, update, delete ... from anon, authenticated`. الكتابة حصراً عبر RPC (TRD 01 §6).
4. **العزل بـ `company_id`** في كل سياسة، ثم نطاق الفرع للجداول المرتبطة بفرع، ثم الإذن للجداول الحساسة (الرواتب، التكلفة، التدقيق).
5. **دوال RLS** (`is_member`, `can_access_branch`, `has_permission`) في مخطط `private`، `security definer`، `search_path = ''`، `stable`، وتُستدعى ملفوفة بـ `(select ...)` حتى تُحسب مرة واحدة لكل استعلام.
6. **العروض (Views)** كلها `with (security_invoker = on)` حتى تطبّق RLS الجداول الأصلية على المستخدم.
7. **Storage**: سياسات على `storage.objects` تقيّد المسار بأول جزء `<company_id>` وبالعضوية والإذن (TRD 01 §11).
8. **Realtime**: غير مستخدم في النسخة الأولى (TRD 08). إن أُضيف لاحقاً: قنوات `postgres_changes` تخضع لـ RLS نفسها، ولا قنوات Broadcast عامة.
9. **الجداول خارج `public`** (`private`, `audit`) غير مكشوفة للـ Data API، ومع ذلك عليها RLS مفعّل كطبقة دفاع إضافية.
10. **RPC الـ `security definer` تتجاوز RLS**، لذلك يجب أن تبدأ كل واحدة منها بـ `private.authorize(...)`، وأن تُرشّح كل استعلام داخلي بـ `company_id = p_company_id` صراحة.

### 2.2 الفحوص الآلية (تُفشل CI)
- استعلام على `pg_class` يفشل إذا وُجد جدول في `public` بدون `relrowsecurity` و`relforcerowsecurity`.
- استعلام يفشل إذا وُجدت سياسة `to public` أو `to anon`.
- استعلام يفشل إذا وُجدت دالة `security definer` في `public` لا تحتوي نصها على `private.authorize(` (باستثناء قائمة صريحة: `public_document_view`, `onboarding_create_company`, `member_accept_invite`, `member_set_pin`, `member_invite_preview`, `my_invitations`, `member_accept_invitation`).
- استعلام يفشل إذا وُجد view بدون `security_invoker`.
- اختبار العزل (TRD 06 §2): لكل جدول، مستخدم شركة A لا يرى صفوف شركة B، والكاشير لا يرى فرعاً آخر.
- **مستشار الأمان في Supabase** (Security Advisor): صفر أخطاء قبل أي نشر.

---

## 3. الفهارس

### 3.1 الالتزامات
1. **كل مفتاح أجنبي مفهرس.**
2. **`company_id` أول عمود** في الفهارس المركّبة لجداول الأعمال، لأنه مطلوب في كل سياسة RLS وكل استعلام.
3. **كل عمود في سياسات RLS مفهرس**: `company_members(user_id, company_id, status)`، `member_branches(member_id, branch_id)`، و`branch_id` في جداول الفروع.
4. **أعمدة الترشيح والترتيب الشائعة** لكل جدول مستندات: `(company_id, branch_id, <date> desc)` و`(company_id, status)`.
5. **فهارس جزئية** للحالات الضيقة: المسودات `where status = 'draft'`، `sync_issues where status = 'open'`، `batches where expiry_date is not null`، العملاء والأصناف `where is_active`.
6. **البحث**: إضافة `pg_trgm` وفهرس GIN على `items(name_ar)` و`customers(name)` للبحث الجزئي؛ الباركود فهرس فريد `(company_id, barcode)`.
7. **القيود الفريدة** كما في TRD 02 (الرموز، الباركود، `client_uuid`، الترقيم).
8. **جداول القيود والحركات**: `journal_lines(company_id, account_id, entry_date)`، `journal_lines(party_type, party_id)`، `stock_moves(company_id, item_id, move_date)`، `stock_moves(source_type, source_id)`، `stock_balances(warehouse_id, item_id, batch_id)` فريد.
9. **التدقيق**: `audit.log(company_id, occurred_at desc)` و`(record_id)`.
10. **عدم المبالغة**: كل فهرس جديد في PR يُذكر سببه (الاستعلام الذي يخدمه).

### 3.2 الفحوص الآلية والمراجعة
- CI يفشل إذا وُجد مفتاح أجنبي بلا فهرس (استعلام الكشف المرجعي من إرشادات Supabase).
- CI يفشل إذا وُجد جدول أعمال بلا فهرس يبدأ بـ `company_id`.
- **اختبار الأداء** **[قرار تقني]**: بيانات بحجم سنة لشركة كبيرة (100 ألف فاتورة، 10 آلاف صنف، مليون حركة مخزون)؛ `EXPLAIN (ANALYZE, BUFFERS)` لأهم 20 استعلاماً وتقريراً، ويجب ألا يظهر `Seq Scan` على الجداول الكبيرة.
- **بعد النشر**: مراجعة شهرية لـ `pg_stat_statements` (الأبطأ والأكثر تكراراً) ومستشار الأداء في Supabase، وحذف الفهارس غير المستخدمة (`pg_stat_user_indexes.idx_scan = 0`) بعد التحقق.
