# T010 — ما يلزم المالك (مرة واحدة)

الترتيب: **الخطوات 1 إلى 4 قبل النشر** (لا تضرّ البرنامج الحالي)، ثم الترحيل ويتبعه الدمج والنشر **مباشرة** (القسم 5 يقول لماذا)، ثم التجربة. لا شيء هنا ينفّذه الكود وحده.

كل من ينضم بدعوة، له حساب أو ليس له، يكتب رمزاً من 8 أرقام يصله على البريد المدعو، ثم يختار **كلمة مرور جديدة**، ويُطلب الدخول من جديد على أجهزته الأخرى. رسالة الرمز فيها الرمز وحده: لا زر ولا رابط، حتى لا يؤكد أحد بضغطة حساباً بدأه غيره.

## 1. قالبان في Supabase (مشروع الإنتاج)

لوحة التحكم ← Authentication ← Emails ← Templates. القالبان **لازمان معاً**:

| القالب، كما تسمّيه اللوحة | من يصله في صفحة الدعوة | العنوان (Subject) | النص |
|---|---|---|---|
| **Confirm sign up** | بريد جديد، أو حساب لم يُؤكَّد | **السطر الكامل تحت الجدول** (فيه عنوانان كما في النص رسالتان) | النص «أ» في آخر الصفحة (`supabase/templates/confirmation.html`) |
| **Magic link or OTP** (في بعض النسخ **Magic Link**) | **كل من له حساب مؤكد** | `رمزك في ميزان · Your Mizan code` | النص «ب» (`supabase/templates/magic_link.html`) |

عنوان **Confirm sign up**، سطر واحد يُلصق كما هو:

```
{{ if eq .RedirectTo (printf "%s/invite" .SiteURL) }}رمزك في ميزان · Your Mizan code{{ else }}أكّد بريدك الإلكتروني في ميزان · Confirm your email{{ end }}
```

احذف القديم كله في وضع Source، والصق، ثم احفظ. لا تغيّر ما بين الأقواس `{{ … }}`. النص «أ» فيه رسالتان يختار Supabase بينهما بالسطر الأول: الرمز وحده لمن طلبه من صفحة الدعوة، ورسالة التسجيل
العادية بزرّها كما هي اليوم لغيره.

**القالبان لازمان بالقدر نفسه:**

- بلا القالب «ب» **لا ينضم أحد له حساب من قبل**: تصله رسالة Supabase الأصلية بالإنجليزية وفيها رابط بلا رمز، والرابط لا يدخله ولا يفتح دعوته.
- بلا القالب «أ» لا يجد المدعو الجديد رمزاً: تصله رسالة التسجيل العادية بزرّ. إن ضغطه وجد دعوته معروضة وأكمل منها، لكن الصفحة التي طلبت الرمز تبقى تنتظر.

الصقهما معاً، ثم جرّب الخطوتين 2 و4 من القسم 6.

## 2. الإعدادات

لوحة التحكم ← Authentication ← Sign In / Providers ← **Email**

| الإعداد | القيمة | لماذا |
|---|---|---|
| Enable Email provider | مفعّل | منه الدخول بكلمة المرور والرمز معاً |
| Allow new users to sign up (أعلى صفحة Sign In / Providers) | مفعّل | المدعو الجديد يُنشأ حسابه بهذا الطلب |
| **Phone provider** (صفحة Sign In / Providers) | **مغلق** | رمز يصل برسالة SMS يترك في الجلسة العلامة نفسها التي يتركها رمز البريد، والقاعدة لا تفرّق بينهما. لو فُتح لاستطاع حساب قديم للبريد المدعو أن ينضم برمز على هاتفه |
| **Google وكل مزوّد آخر** (Apple، Azure، GitHub، SAML…) | **مغلق** | من يدخل بها لا يكتب كلمة مرور ولا رمزاً منا. فمن ملك الصندوق من قبل وربطه بحساب Google يبقى يدخل به بعد أن يغيّر الجديد كلمة المرور |
| **Allow manual linking** (ربط حسابات المزوّدين) | **مغلق** | ربط بدأه صاحب سابق قبل الانضمام يكتمل بعده |
| **Passkeys** | **مغلق** | مفتاح سجّله صاحب الصندوق السابق على هاتفه يبقى يفتح الحساب بعد تغيير كلمة المرور |
| Confirm email | مفعّل | كما هو منذ الإطلاق |
| Secure password change | مفعّل | كما هو منذ الإطلاق. من مضى على دخوله أكثر من يوم لا يغيّر كلمته إلا برمز جديد. المنضم بدعوة رمزه عمره أقل من ساعة، فلا يمنعه |
| **Require current password** (Require current password when updating) | **مغلق** | المدعو يختار كلمة جديدة بدل كلمة قد لا يعرفها. لو فُعّل لتوقف كل من له حساب عند هذه الخطوة |
| Minimum password length | **8** | الصفحة تقول «8 أحرف على الأقل» |
| Password requirements | **No required characters** | إن طلبت أرقاماً أو رموزاً رفض Supabase كلمات تقبلها الصفحة، فتقول «سهلة التخمين» لا السبب الحقيقي |
| Prevent use of leaked passwords | كما تشاء | إن فعّلته قالت الصفحة إن الكلمة «سهلة التخمين أو ظهرت في تسريب» |
| Secure email change | مفعّل | تغيير البريد يؤكَّد من الصندوقين |
| **Email OTP Length** | **8** | قرارك. حتى تغيّره يصل رمز من 6 أرقام، والصفحة تقبله |
| Email OTP Expiration | **3600** ثانية (ساعة) | الرسالة تقول «ساعة واحدة». لا تزدها |

لوحة التحكم ← Authentication ← **Rate Limits**

| الإعداد | القيمة | لماذا |
|---|---|---|
| Rate limit for token verifications | **30 كل 5 دقائق** لكل عنوان (وهي القيمة الأصلية). إن سمحت اللوحة بأقل فاجعلها **15** | يحدّ من تخمين الرمز. لا تنزل عن 15: مشتركو الهاتف في شبكة واحدة يظهرون بعنوان واحد، وروابط تأكيد البريد واستعادة كلمة المرور تُعدّ من الحد نفسه |
| Minimum interval per user (في إعدادات SMTP) | **60** ثانية | عدّاد «أعد إرسال الرمز» في الصفحة 60 ثانية |
| Rate limit for sending emails | **اتركها كما هي الآن** (قرارك) | انظر «حين يُبلغ حد الرسائل» تحت الجدول |

**حين يُبلغ حد الرسائل:** كل من ينضم يحتاج رسالة رمز، له حساب أو ليس له، وهذه الرسائل تُعدّ مع رسائل التسجيل واستعادة كلمة المرور. إن بلغ عددها في الساعة الحد، يضغط المدعو «أرسل لي الرمز» فتقول له الصفحة:
«لم يُرسل الرمز: بلغت الرسائل حدها في هذه الساعة. دعوتك محفوظة، فأعد المحاولة بعد ساعة من الرابط نفسه.» لا تقول إن رمزاً أُرسل، ولا تضيع الدعوة. رسائل الدعوة نفسها تخرج من Resend ولا تُعدّ من هذا الحد.

## 3. عنوان الموقع (يعتمد عليه القالب «أ»)

لوحة التحكم ← Authentication ← URL Configuration

- **Site URL** بالضبط `https://app.mizan-erp-sd.com`، بلا `/` في آخره.
- **Redirect URLs** فيها `https://app.mizan-erp-sd.com/**` (كما في `docs/ops/auth-email.md`).

إن اختلف أحدهما عن العنوان الذي يفتحه المدعو تصل المدعوَّ الجديدَ رسالةُ التسجيل العادية بلا رمز.

## 4. البريد في Vercel (لا جديد إن كانت مضبوطة)

رسالة الدعوة تخرج من التطبيق بالمتغيرين نفسيهما اللذين تستعملهما رسائل الاشتراك: `RESEND_API_KEY` (إرسال فقط) و`MIZAN_MAIL_FROM` (نطاق موثّق في Resend). إن غاب أحدهما
تبقى الدعوة قائمة وتظهر «تعذّر إرسال البريد» ويعمل الرابط المنسوخ.

- `MIZAN_MAIL_FROM` هو المرسل الذي يراه المدعو. الأفضل اسم وعنوان عامّان، مثل `ميزان <no-reply@auth.mizan-erp-sd.com>`، لا عنوان الفوترة.
- في Resend ← Domains ← النطاق المرسل: اترك **Click tracking** و**Open tracking** مغلقين. تتبّع النقر يمرّر رابط الدعوة على خادم آخر قبل صفحتنا.
- لا تضبط `RESEND_BASE_URL`: هو للاختبارات وحدها، والتطبيق يتجاهل أي قيمة ليست على الجهاز نفسه.

## 5. الترحيل

تسعة ملفات بالترتيب ومن غير توقف بينها، `20270124000001` إلى `20270124000009`، ثم الدمج والنشر **بعدها مباشرة**. الكود الجديد لا يعمل قبلها.

**الفجوة بين الترحيل والنشر دقائق، وهذا ما يحدث فيها:** البيع والمشتريات وكل العمل اليومي يستمر كما هو. الدعوات وحدها تتعطل، لأن الموقع القديم لا يعرف الرمز ولا كلمة المرور الجديدة:

- من يفتح رابط دعوة ويضغط «اقبل» في الموقع القديم **يُرفض**. دعوته تبقى، ويعمل رابطه نفسه بعد النشر.
- من سجّل وهو مدعو ثم أكّد بريده في تلك الدقائق تُمحى كلمة المرور التي كتبها، ولا يقول له الموقع القديم لماذا. بعد النشر يفتح رابط الدعوة فيختار كلمته.

فاختر ساعة هادئة، ولا ترسل دعوات قبلها بقليل. إن تأخر النشر فلا يضيع شيء، لكن لا ينضم أحد حتى يتم.

تضيف الملفات 5 دوال عامة (200 ← 205)، وجدولين خاصين (الروابط الصادرة، ووقت آخر تغيير لكلمة مرور كل حساب: الوقت وحده، لا الكلمة ولا بصمتها)، وسبعة أعمدة على `company_members` لا يقرؤها أحد مباشرة.

**ستة مشغّلات (triggers) على جدول Supabase نفسه `auth.users`:**

| المشغّل (الملف) | ماذا يفعل | ما يكلّفه حذفه |
|---|---|---|
| `mz_password_set` (1) | يكتب وقت تغيير كلمة المرور؛ يسأله بابا الانضمام: هل تغيّرت **بعد** الرمز؟ | **لا ينضم أحد** |
| `mz_invited_password_unproved` (7) | حين يُؤكَّد بريد مدعو (ولو انتهت دعوته) تُمحى الكلمة التي كُتبت قبل التأكيد | من سجّل ببريد مدعو قبل صاحبه تبقى كلمته صالحة، فيدخل حسابه |
| `mz_invited_email_change` (7) | يرفض نقل حساب إلى بريد له دعوة مفتوحة | ينقل غريب حسابه وكلمته إلى البريد المدعو إن ضغط صاحبه رسالة التأكيد |
| `mz_password_ends_email_change` (7) | كلمة جديدة تنهي طلب «تغيير البريد» الذي لم يكتمل | طلب بدأه صاحب سابق يبقى ينتظر ضغطة. ومن كان على حسابه طلب كهذا لا ينضم حتى يُلغى |
| `mz_password_of_live_session` (9) | خلال 15 دقيقة من الانضمام: كلمة مرور لا تترك للحساب جلسة تُرفض، لأن من أرسلها جلسته مغلقة | طلب «غيّر كلمتي» أمسكه الصاحب السابق قبل الانضمام وأطلقه بعده يأخذ الحساب |
| `mz_joined_address_stays` (9) | خلال 15 دقيقة من الانضمام: بريد الحساب وهاتفه لا يتغيران | طلب تغيير بريد أمسكه الصاحب السابق يصل بعد الانضمام وينتظر ضغطة |

أثر جانبي واحد: كلمة مرور تضعها أنت لعضو من لوحة Supabase تُرفض في أول 15 دقيقة من انضمامه. «نسيت كلمة المرور» تعمل.

**وسياسة واحدة على `storage.objects`:** `live_session` (الملف 8)، مقيِّدة (restrictive) لكل العمليات: جلسة أُغلقت لا تقرأ ملفاً ولا ترفعه، بجانب `mfa_aal2` القائمة.

**لا تحذف شيئاً من هذه.** لعطل طارئ في الدخول نفسه: `drop trigger <الاسم> on auth.users;` للمشغّل المعطّل وحده، ثم إعادته من ملفه.

والملف **الثامن** يعيد تعريف `private.check_request` (تعمل قبل كل طلب): من قبل دعوة خلال آخر سبعة أيام يجب أن تكون جلسته قائمة. فمن كان داخلاً بالحساب قبل انضمام صاحبه الجديد يُمنع فوراً لا بعد ساعة.

### العودة إلى الموقع القديم بعد الترحيل

إن أُعيد نشر الموقع القديم (Vercel) لأي سبب والترحيل مطبَّق: العمل اليومي يستمر، **والدعوات تتوقف كلها** حتى يعود الجديد، ولا تضيع. ولا يعرف القديم الجلسة المغلقة، فيرى العضو الجديد صفحات خطأ بدل صفحة الدخول. لذلك يُنفَّذ معه السطر
الواحد «أوقف فحص الجلسة» من القسم التالي، ثم يُعاد حين يعود الجديد. قاعدة البيانات لا تُرجع.

### للمنفّذ (الجزء الذي لا يخص المالك)

الترتيب: (1) القوالب والإعدادات، الأقسام 1 إلى 4. (2) الفحوص قبل الترحيل. (3) الملفات التسعة بلا توقف. (4) سد ثغرة الروابط. (5) الفحوص بعده. (6) النشر فوراً. (7) تجربة القسم 6.

`private.check_request` تعمل قبل **كل** طلب، فخطأ فيها يوقف البرنامج كله؛ لذلك الفحوص.

**(2) قبل الترحيل** (قراءة فقط؛ أعمدة السطر الأول كلها `t`، والعدد الأخير **صفر**):

```sql
select has_table_privilege('postgres', 'auth.sessions', 'select')  as reads_sessions,
       has_table_privilege('postgres', 'auth.users', 'select')     as reads_users,
       has_table_privilege('postgres', 'auth.users', 'update')     as locks_users,      -- «for update» في بابي الانضمام
       has_table_privilege('postgres', 'auth.users', 'trigger')    as adds_triggers,
       has_table_privilege('postgres', 'auth.users', 'references') as refers_users;
select pg_get_userbyid(p.proowner) as owner from pg_proc p where p.oid = 'private.check_request()'::regprocedure;   -- postgres
select indexdef from pg_indexes where schemaname = 'auth' and tablename = 'sessions';                               -- فهرس على user_id
select count(*) from auth.sessions;
-- كلمة مرور ليست بصمة bcrypt: إن وُجدت فتشفير قاعدة Auth مفعّل أو الحساب مستورد، ولا ينضم أصحابها. يجب أن يكون 0، وإلا فتوقف واسأل
select count(*) as not_plain_bcrypt from auth.users where coalesce(encrypted_password, '') <> '' and encrypted_password !~ '^\$2[aby]\$[0-9][0-9]\$';
```

**(4) سد ثغرة الروابط:** دعوة صدرت بين الملفين 1 و2 لا سجل لرابطها، فيقول «غير صحيح». الملف التاسع يعيد في آخره كتلة `BACKFILL T10-TOKENS` فيسدّها. إن طُبّقت الملفات متفرقة، أو لإعادة التأكد، تُنفَّذ الكتلة نفسها من آخر الملف التاسع مرة أخرى: لا تكرر شيئاً.

```sql
select count(*) as links_without_record from public.company_members m   -- يجب أن يكون 0
 where m.status = 'invited' and m.user_id is null and m.invite_token_hash is not null
   and not exists (select 1 from private.member_invite_tokens t where t.token_hash = m.invite_token_hash);
```

**(5) بعد الترحيل وقبل النشر** (المعاملة تُلغى في آخرها، فلا يُكتب شيء):

```sql
begin;
-- المالك يقرأ الجلسات من داخل الدالة نفسها: لحساب داخل الآن الجواب t
select set_config('request.jwt.claims', (select jsonb_build_object('sub', s.user_id, 'role', 'authenticated', 'session_id', s.id)::text from auth.sessions s order by s.created_at desc limit 1), true) is not null;
select private.session_live();
-- الكلفة: عشرة آلاف نداء. المتوقع نحو ربع ثانية، ولا يُقبل فوق ثانيتين (18 إلى 23 جزءاً من مليون من الثانية للنداء؛ كانت 3 تقريباً)
select set_config('request.method', 'GET', true);
explain (analyze, timing off) select private.check_request() from generate_series(1, 10000);
rollback;
select tgname, tgenabled, tgdeferrable from pg_trigger where tgrelid = 'auth.users'::regclass and tgname like 'mz\_%' order by 1;         -- ستة، O؛ وواحد مؤجَّل: mz_password_of_live_session
select policyname, permissive, cmd from pg_policies where schemaname = 'storage' and tablename = 'objects' and permissive = 'RESTRICTIVE';  -- live_session و mfa_aal2
```

ثم يُفتح الموقع القائم ويُدخَل إليه مرة: صفحة واحدة تفتح تكفي.

**أوقف فحص الجلسة** (كل طلب يُرفض بـ401، أو بطء واضح، أو عودة إلى الموقع القديم). سطر واحد يعمل في لحظة ولا يمس غيره:

```sql
create or replace function private.require_live_session() returns void
language plpgsql stable security definer set search_path = '' as $$ begin return; end $$;
```

**وأعده:**

```sql
create or replace function private.require_live_session() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.session_live() then
    raise exception using errcode = 'PT401', message = 'NOT_AUTHENTICATED';
  end if;
end $$;
```

ولإعادة جسم `private.check_request` السابق بحروفه: الأسطر 102 إلى 171 من `supabase/migrations/20261126051042_platform_rate_limit.sql` كما هي. ولإيقاف السؤال عن الملفات: `drop policy live_session on storage.objects;`، وإعادته من الملف الثامن.

## 6. تجربة بعد النشر (5 دقائق)

1. من «المستخدمون» ادعُ بريداً لك ليس له حساب. تظهر البطاقة تحت الزر: «أرسلنا رسالة الدعوة».
2. افتح الرسالة من الهاتف واضغط «انضم إلى الشركة»: ترى الشركة والدور والبريد. اضغط «أرسل لي الرمز».
3. تصل رسالة ثانية فيها 8 أرقام **ولا زر فيها ولا رابط**. اكتبها، ثم اسماً وكلمة مرور: أنت داخل الشركة، بلا شاشة «أنشئ شركة». إن رأيت زراً أو لم ترَ رمزاً فراجع الخطوتين 1 و3.
4. ادعُ بريداً آخر لك **له حساب** (هذا يجرّب القالب «ب»). بعد الرمز يطلب «كلمة المرور الجديدة». جرّب القديمة أولاً: يرفضها. ثم اكتب كلمة جديدة وانضم. تأكد من أمرين: كلمتك القديمة لم تعد تدخل، والمتصفح الذي كنت داخلاً منه من قبل يذهب إلى صفحة الدخول ويقول «أُغلقت جلستك على هذا الجهاز».
5. عُد إلى «المستخدمون»: الاسم بجانب البريد، و«قبل الدعوة في …» و«آخر دخول: …».
6. اضغط «اخرج» في الهاتف: يسألك «من هذا الجهاز» أو «من كل الأجهزة». اختر الأول: الحاسوب يبقى داخلاً (كان الخروج من جهاز يُخرج من كلها).
7. ومن صفحة التسجيل العادية أنشئ حساباً ببريد ثالث: رسالته بزر «أكّد البريد» كما كانت.

8. **بعد التجربة** أوقف العضوين التجريبيين: «المستخدمون» ← العضو ← «أوقف»، وألغِ كل دعوة تجريبية بقيت.

### هاتف ضاع

من أي جهاز آخر: «اخرج» ← **«اخرج من كل الأجهزة»**، ثم ادخل من جديد. إن خشيت أن أحداً يعرف كلمة المرور فاستعمل «نسيت كلمة المرور؟»: الكلمة الجديدة تُخرج الحساب من كل جهاز آخر أيضاً. صفحة مفتوحة على الهاتف قد تبقى تعمل حتى ساعة. وللمالك
أن يوقف عضواً فوراً من «المستخدمون»: يتوقف في اللحظة نفسها. وإن كان بريد العمل مفتوحاً على الهاتف فغيّر كلمة مرور **البريد** أولاً.

## 7. ما يبقى، بكلام واضح

أُغلق كل ما وجده المراجعون مما يستطيع البرنامج إغلاقه. وهذا ما لا يستطيعه:

1. **من يقرأ صندوق البريد يفتح حسابه.** هذا أصل كل نظام يعيد كلمة المرور بالبريد. إن انتقل صندوق المحل إلى موظف جديد **فغيّروا كلمة مرور الصندوق نفسه أولاً**، ثم أرسل الدعوة. من بقي يقرأ الصندوق يستطيع أن ينضم قبل صاحبه، أو أن يطلب رمزاً بعده.
2. **صاحب سابق كان الصندوق معه خلال الساعة الأخيرة:** رمز وصل قبل تسليم الصندوق يصلح ساعة ما لم يختر الجديد كلمته، وتسجيل دخول بدأه من رسالة ولم يكمله (رمز PKCE في Supabase) يعيش خمس دقائق ولو تغيّرت الكلمة. فاترك ساعة بين تغيير كلمة الصندوق والدعوة.
3. **التحقق بخطوتين الذي فعّله صاحب سابق** لا يتجاوزه الجديد من الصفحة. يتواصل مدير الشركة مع فريق ميزان.
4. **المزوّدون وPasskeys والهاتف وManual linking تبقى مغلقة** (القسم 2). قاعدة البيانات لا ترى هذه الإعدادات، فلو فُتح أحدها عاد طريق للصاحب السابق.
5. **رابط ملف** (صورة مرفق أو إيصال) وقّعته جلسة قبل إغلاقها يفتح ذلك الملف وحده حتى تنتهي مدته، ساعة على الأكثر.
6. **طلب أُمسك مفتوحاً أثناء الانضمام:** ما يصل متأخراً إلى Supabase Auth من جلسة أُغلقت لا يغيّر كلمة المرور ولا البريد ولا الهاتف ولا يضيف خطوة ثانية. يستطيع أن يغيّر الاسم المكتوب على الحساب في Supabase، وهو لا يظهر في الشركة ولا يفتح شيئاً.
7. **بعد سبعة أيام من القبول** لا يُسأل عن الجلسات المغلقة، وكذلك من لم ينضم بدعوة: جلسة أُغلقت قد تقرأ حتى تنتهي مدة توكنها، ساعة. لا ترفع عمر التوكن (JWT expiry) عن ساعة.
8. **إزعاج بالرموز والدعوات:** من يعرف بريداً مدعواً يستطيع أن يطلب له رمزاً كل دقيقة، **وكل رمز جديد يُبطل ما قبله**، فيكتب المدعو آخر رمز وصله. ومن يعرف الرابط يستطيع أن يشغله بآلاف القراءات فيمنع فتحه وقتاً (جدار الشبكة يوقفه). وثلاثة حسابات متواطئة تستهلك رسائل الدعوة الخمس لبريد في يوم، والرابط يعمل. لا ينضم أحد بشيء من ذلك.
9. **حد رسائل Supabase في الساعة** (قرارك تركه): إن بُلغ لا ينضم أحد حتى تنقضي الساعة. الدعوة محفوظة، والصفحة تقول ذلك.
10. **الكاشير يتوقف عن البيع** حين تُغلق جلسته حتى يدخل أحد عليه من جديد. يحتفظ بكل بيع لم يُرفع ويقول إنه يحتاج دخولاً، ويرفعه حين يدخل **الحساب نفسه**. لا تمسح بيانات المتصفح قبل ذلك. فلا تدعُ حساب الكاشير إلى شركة أخرى، ولا تضغط «من كل الأجهزة» به، في وقت البيع.

## النص «أ»: Confirm sign up

```html
{{ if eq .RedirectTo (printf "%s/invite" .SiteURL) }}<!doctype html>
<html lang="ar" dir="rtl">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="color-scheme" content="light" />
    <title>رمزك في ميزان</title>
  </head>
  <body style="margin:0;padding:0;background:#f7f3ec;">
    <!-- Mizan auth email. No images and no tracking pixels: the wordmark is text. Arabic first, one English line under it. -->
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f7f3ec;">
      <tr>
        <td align="center" style="padding:24px 12px;">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background:#ffffff;border:1px solid #e4dacb;border-radius:8px;">
            <tr>
              <td style="padding:20px 24px;background:#0f3d3e;border-radius:8px 8px 0 0;font-family:Tahoma,'Segoe UI',Arial,sans-serif;font-size:22px;font-weight:600;color:#ffffff;text-align:right;">
                ميزان
              </td>
            </tr>
            <tr>
              <td style="padding:24px;font-family:Tahoma,'Segoe UI',Arial,sans-serif;color:#0a0f14;text-align:right;">
                <h1 style="margin:0 0 12px;font-size:20px;line-height:1.4;font-weight:600;color:#0a0f14;">رمزك للانضمام إلى الشركة</h1>
                <p style="margin:0 0 12px;font-size:16px;line-height:1.7;color:#2a4045;">عُد إلى صفحة الدعوة التي فتحتها، واكتب فيها هذا الرمز:</p>
                <p dir="ltr" style="margin:0 0 20px;padding:14px 8px;background:#eef5f5;border:1px solid #ddebec;font-size:32px;line-height:40px;font-weight:700;letter-spacing:6px;color:#0f3d3e;text-align:center;">{{ .Token }}</p>
                <p style="margin:0 0 20px;font-size:14px;line-height:1.7;color:#4a6366;">يصلح الرمز ساعة واحدة ولمرة واحدة. إن أغلقت الصفحة فافتح رابط الدعوة من جديد.</p>
                <p style="margin:0;font-size:13px;line-height:1.6;color:#4a6366;">الرمز لك وحدك، فلا ترسله إلى أحد، ولو قال إنه من ميزان أو من الشركة. وإن لم تطلبه فتجاهل هذه الرسالة ولن يتغير شيء.</p>
                <hr style="margin:20px 0;border:0;border-top:1px solid #e4dacb;" />
                <p dir="ltr" style="margin:0;font-size:13px;line-height:1.6;color:#4a6366;text-align:left;">Go back to the invitation page and type the code above. It works once, for one hour. Never share it. If you did not ask for it, ignore this message.</p>
              </td>
            </tr>
          </table>
        </td>
      </tr>
    </table>
  </body>
</html>
{{ else }}<!doctype html>
<html lang="ar" dir="rtl">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="color-scheme" content="light" />
    <title>أكّد بريدك الإلكتروني</title>
  </head>
  <body style="margin:0;padding:0;background:#f7f3ec;">
    <!-- Mizan auth email. No images and no tracking pixels: the wordmark is text. Arabic first, one English line under it. -->
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f7f3ec;">
      <tr>
        <td align="center" style="padding:24px 12px;">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background:#ffffff;border:1px solid #e4dacb;border-radius:8px;">
            <tr>
              <td style="padding:20px 24px;background:#0f3d3e;border-radius:8px 8px 0 0;font-family:Tahoma,'Segoe UI',Arial,sans-serif;font-size:22px;font-weight:600;color:#ffffff;text-align:right;">
                ميزان
              </td>
            </tr>
            <tr>
              <td style="padding:24px;font-family:Tahoma,'Segoe UI',Arial,sans-serif;color:#0a0f14;text-align:right;">
                <h1 style="margin:0 0 12px;font-size:20px;line-height:1.4;font-weight:600;color:#0a0f14;">أكّد بريدك الإلكتروني</h1>
                <p style="margin:0 0 20px;font-size:16px;line-height:1.7;color:#2a4045;">شكراً لانضمامك إلى ميزان. اضغط الزر لتأكيد بريدك وإكمال إنشاء حسابك.</p>
                <table role="presentation" cellpadding="0" cellspacing="0" width="100%">
                  <tr>
                    <td align="center" style="border-radius:4px;background:#0f3d3e;">
                      <a href="{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&amp;type=signup&amp;next={{ .RedirectTo }}" style="display:block;padding:14px 24px;min-height:20px;font-size:16px;font-weight:600;line-height:20px;color:#ffffff;text-decoration:none;text-align:center;">أكّد البريد</a>
                    </td>
                  </tr>
                </table>
                <p style="margin:20px 0 0;font-size:13px;line-height:1.6;color:#4a6366;">إذا لم تنشئ حساباً في ميزان، تجاهل هذه الرسالة ولن يتغير شيء.</p>
                <hr style="margin:20px 0;border:0;border-top:1px solid #e4dacb;" />
                <p dir="ltr" style="margin:0;font-size:13px;line-height:1.6;color:#4a6366;text-align:left;">Confirm your email to finish creating your Mizan account. If you did not sign up, ignore this message.</p>
                <p dir="ltr" style="margin:12px 0 0;font-size:12px;line-height:1.6;color:#4a6366;text-align:left;word-break:break-all;">
                  If the button does not work, copy this link into your browser:<br />
                  <a href="{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&amp;type=signup&amp;next={{ .RedirectTo }}" style="color:#2e6f73;">{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&amp;type=signup&amp;next={{ .RedirectTo }}</a>
                </p>
              </td>
            </tr>
          </table>
        </td>
      </tr>
    </table>
  </body>
</html>
{{ end }}
```

## النص «ب»: Magic link or OTP

```html
<!doctype html>
<html lang="ar" dir="rtl">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="color-scheme" content="light" />
    <title>رمزك في ميزان</title>
  </head>
  <body style="margin:0;padding:0;background:#f7f3ec;">
    <!-- Mizan auth email. No images and no tracking pixels: the wordmark is text. Arabic first, one English line under it. -->
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f7f3ec;">
      <tr>
        <td align="center" style="padding:24px 12px;">
          <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background:#ffffff;border:1px solid #e4dacb;border-radius:8px;">
            <tr>
              <td style="padding:20px 24px;background:#0f3d3e;border-radius:8px 8px 0 0;font-family:Tahoma,'Segoe UI',Arial,sans-serif;font-size:22px;font-weight:600;color:#ffffff;text-align:right;">
                ميزان
              </td>
            </tr>
            <tr>
              <td style="padding:24px;font-family:Tahoma,'Segoe UI',Arial,sans-serif;color:#0a0f14;text-align:right;">
                <h1 style="margin:0 0 12px;font-size:20px;line-height:1.4;font-weight:600;color:#0a0f14;">رمزك للانضمام إلى الشركة</h1>
                <p style="margin:0 0 12px;font-size:16px;line-height:1.7;color:#2a4045;">عُد إلى صفحة الدعوة التي فتحتها، واكتب فيها هذا الرمز:</p>
                <p dir="ltr" style="margin:0 0 20px;padding:14px 8px;background:#eef5f5;border:1px solid #ddebec;font-size:32px;line-height:40px;font-weight:700;letter-spacing:6px;color:#0f3d3e;text-align:center;">{{ .Token }}</p>
                <p style="margin:0 0 20px;font-size:14px;line-height:1.7;color:#4a6366;">يصلح الرمز ساعة واحدة ولمرة واحدة. إن أغلقت الصفحة فافتح رابط الدعوة من جديد.</p>
                <p style="margin:0;font-size:13px;line-height:1.6;color:#4a6366;">الرمز لك وحدك، فلا ترسله إلى أحد، ولو قال إنه من ميزان أو من الشركة. وإن لم تطلبه فتجاهل هذه الرسالة ولن يتغير شيء.</p>
                <hr style="margin:20px 0;border:0;border-top:1px solid #e4dacb;" />
                <p dir="ltr" style="margin:0;font-size:13px;line-height:1.6;color:#4a6366;text-align:left;">Go back to the invitation page and type the code above. It works once, for one hour. Never share it. If you did not ask for it, ignore this message.</p>
              </td>
            </tr>
          </table>
        </td>
      </tr>
    </table>
  </body>
</html>
```
