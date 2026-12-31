# إعداد نموذج دورة ERP في الموقع التسويقي

الترحيل: `supabase/migrations/20270201000001_marketing_course.sql`. لا يعدّل شيئاً قائماً، ويُنشئ `schema` اسمه `marketing` ودوراً اسمه `marketing_writer`.

**لا يُطبَّق قبل ترحيلات T013 الدفعة 2 الخمسة (`20270131*`)**: فحصها المسبق ينتظر السجل 152 وبصمات محددة. بعدها السجل 157، ويصير 158 بهذا الملف. وإن سبقه ترحيل آخر فالعدد يزيد بمقداره.
وكل بصمة مخطط تُؤخذ بعده تُحسب من جديد.

## 1. التطبيق على الإنتاج (بموافقة المالك)
قبل التطبيق: السجل عند آخر ترحيل من `20270131*`، ونتيجة هذا الاستعلام فارغة ثم 0:
```sql
select to_regnamespace('marketing'), (select count(*) from pg_roles where rolname = 'marketing_writer');
```
**لا يُلصق ملف الترحيل نفسه**، لأنه لا يكتب صفه في سجل الترحيلات. يُبنى ملف التطبيق بالأداة المعتادة، ثم يُنفَّذ كاملاً مرة واحدة:
```
node scripts/ops/build-apply-files.mjs --glob 'supabase/migrations/20270201000001*' --prev 20270131000005 --out /path/outside/the/repo/course-apply --label COURSE
```
إن كان آخر ترحيل على الإنتاج غير `20270131000005` فيُكتب رقمه في `--prev`. بصمة الترحيل (md5): `8efe3fb71477a4e5c56851d2c76ce220`.

بعد التطبيق:
```sql
select count(*), max(version) from supabase_migrations.schema_migrations;   -- العدد السابق + 1، '20270201000001'
-- 0 صفوف: لا دور من أدوار الواجهة البرمجية يدخل marketing أو يقرأ عموداً أو يستدعي دالة
select r, c.relname from unnest(array['anon', 'authenticated', 'service_role']) r, pg_class c
 where c.relnamespace = 'marketing'::regnamespace and c.relkind in ('r', 'v') and (has_schema_privilege(r, 'marketing', 'usage') or has_any_column_privilege(r, c.oid, 'select, insert, update'))
union all
select r, p.proname from unnest(array['anon', 'authenticated', 'service_role']) r, pg_proc p where p.pronamespace = 'marketing'::regnamespace and has_function_privilege(r, p.oid, 'execute');
-- 0 صفوف: حساب الموقع لا يقرأ شيئاً في marketing
select c.relname from pg_class c where c.relnamespace = 'marketing'::regnamespace and c.relkind in ('r', 'v') and has_any_column_privilege('marketing_writer', c.oid, 'select, update');
-- 0 صفوف: ولا يستدعي دالة من النظام
select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private', 'audit', 'auth', 'storage') and p.prorettype <> 'event_trigger'::regtype
   and has_schema_privilege('marketing_writer', n.oid, 'usage') and has_function_privilege('marketing_writer', p.oid, 'execute');
```
```sql
-- marketing وpublic فقط (وقد يظهر extensions). ظهور net أو http أو cron أو vault: توقّف، ولا تُعطَ كلمة المرور قبل حلّه.
select nspname from pg_namespace where has_schema_privilege('marketing_writer', oid, 'usage') and nspname !~ '^pg_' and nspname <> 'information_schema';
```
`pg_net` غير مثبّتة على الإنتاج (فُحص 2026-12-31). من يثبّتها لاحقاً يُعيد هذا الفحص: إصداراتها قبل 1.0.0 تفتح ردود الطلبات لكل حساب في القاعدة.

وفي Settings ← API ← Exposed schemas: `marketing` غير موجود، ولا يُضاف أبداً.

**التراجع** (قبل وجود أي تسجيل حقيقي فقط؛ بعده القاعدة في `rollback.md`: إصلاح إلى الأمام):
```sql
begin;
drop schema marketing cascade;
drop role marketing_writer;
delete from supabase_migrations.schema_migrations where version = '20270201000001';
commit;
```

## 2. كلمة المرور (المالك بيده)
كلمة عشوائية من 32 حرفاً أو أكثر (حروف وأرقام فقط، حتى لا تحتاج ترميزاً في الرابط)، من مدير كلمات المرور. لا تُرسل في محادثة ولا تُكتب في المستودع.
```sql
alter role marketing_writer login password '…';
```
بعلامة الاقتباس المفردة كما هنا: Supabase يخفي الكلمة في السجلات عند نجاح الأمر. **إن فشل الأمر فقد تبقى الكلمة ظاهرة في السجل، فولّد كلمة أخرى.** وبعد النجاح احذف الاستعلام من قائمة المحرر (Snippets) إن حُفظ فيها.

## 3. Turnstile (المالك، لوحة Cloudflare)
Widget جديد باسم «Mizan course»، النوع Managed، النطاق `mizan-erp-sd.com`. للمعاينات يُستخدم widget آخر بنطاق المعاينة.

## 4. متغيرات مشروع `mizan-landing` في Vercel
| المتغير | القيمة | النوع |
|---|---|---|
| `COURSE_DB_URL` | رابط Transaction pooler من زر Connect (المنفذ 6543)، بالمستخدم `marketing_writer.<project-ref>` وكلمة المرور أعلاه، وبلا `sslmode` في آخره | سري |
| `COURSE_DB_CA` | نص شهادة SSL من Database ← Settings ← SSL Configuration ← Download certificate | عادي |
| `TURNSTILE_SECRET_KEY` | المفتاح السري | سري |
| `NEXT_PUBLIC_TURNSTILE_SITE_KEY` | مفتاح الموقع | عام |
| `RESEND_API_KEY` | مفتاح جديد باسم «Mizan landing» بصلاحية Sending access فقط ومحصور في `auth.mizan-erp-sd.com` | سري |
| `MIZAN_MAIL_FROM` | `ميزان <no-reply@auth.mizan-erp-sd.com>` | عادي |

Production يشير إلى الإنتاج، وPreview إلى مشروع التطوير (بعد تطبيق الملف نفسه عليه). **`RESEND_API_KEY` لا يُضبط في Preview**: لكل قاعدة عدّادها، فقد تتجاوزان معاً حصة اليوم. ثم يُعاد النشر، لأن مفتاح الموقع يُقرأ وقت البناء. من دونه تعرض الصفحة «التسجيل يفتح قريباً» مع زر واتساب.

## 5. حدود الإرسال (rate limiting)
| الحد | القيمة | أين |
|---|---|---|
| فحص الروبوتات Turnstile | كل إرسال | الخادم |
| لكل زائر (عنوان الشبكة)، ولكل شبكة IPv6 كبيرة | 60 و120 في الساعة | `marketing.course_visitor_allowed` |
| للشخص الواحد (الرقم مع البريد) | 3 في اليوم | مشغّل الجدول |
| الموقع كله | 300 في الساعة | مشغّل الجدول |
| رسائل التأكيد: الموقع | 60 في اليوم | `marketing.course_mail_allowed` |
| رسائل التأكيد: الزائر الواحد | 10 في الساعة و20 في اليوم | نفسها |
| رسائل التأكيد: صندوق البريد الواحد | 2 في اليوم | نفسها |

- الحد للرقم **مع** البريد، لا لأحدهما وحده: وإلا استطاع أي شخص أن يستهلك حصة غيره ويمنعه من التسجيل.
- عنوان الزائر لا يُحفظ: يصل إلى القاعدة رمز مشفّر يتغير كل يوم، ولا يُقرأ منه العنوان إلا بالمفتاح المحفوظ في Vercel. تُحذف الرموز الأقدم من يوم مع الإرسال التالي.
- حد الزائر واسع لأن كثيراً من هواتف السودان تخرج بعنوان واحد من شركة الاتصالات. يُرفع بترحيل صغير قبل حملة في جامعة واحدة.
- **يُتحقق قبل الافتتاح** أن `mizan-erp-sd.com` في Cloudflare بحالة DNS only (السحابة رمادية). لو كانت Proxied لظهر الزوار كلهم بعنوان Cloudflare وتقاسموا حداً واحداً.
- **جدار Vercel** (بموافقة المالك، مشروع `mizan-landing` ← Firewall ← Rules): قاعدة Rate Limit على المسار `/api/course` والطريقة POST، المفتاح IP، 60 طلباً في 10 دقائق. **شرط للافتتاح بوضع المنع (Deny)**؛ تُجرَّب قبله بوضع Log. توقف السيل قبل الخادم وTurnstile، ولا شيء غيرها يحدّ الطلبات التي ترسب في Turnstile. وحدها لا تكفي، لأن عدّادها لكل منطقة ونافذتها قصيرة.

## 6. رسالة التأكيد
تخرج بعد حفظ التسجيل بلغة النموذج، والرد عليها يصل إلى `info@mizan-erp-sd.com`. من دون متغيريها يُحفظ التسجيل ولا تخرج رسالة، والصفحة لا تقول إنها أُرسلت.

لا تخرج رسالة إلى نطاق لا يستقبل البريد، لأن الرسائل المرتدة تضر سمعة المرسِل.

**السقف 60 رسالة في اليوم** (الدالة `marketing.course_mail_allowed`): خطة Resend المجانية 100 رسالة يومياً لكل شيء، ومنها رموز دخول النظام ودعواته. بعد السقف تُحفظ التسجيلات بلا رسائل. قبل حملة إعلانية للدورة: ترقية خطة Resend، ثم ترحيل صغير يرفع الرقم.

**خطر باقٍ:** المرسِل `auth.mizan-erp-sd.com` هو نفسه مرسِل رموز دخول النظام، ومفتاحه في مشروع الموقع. الفصل الكامل: حساب Resend مستقل للدورة بنطاق فرعي خاص (مثل `course.mizan-erp-sd.com`)، بلا تغيير في الكود، فقط `RESEND_API_KEY` و`MIZAN_MAIL_FROM`.

## 7. الاطلاع على المسجّلين
Table Editor ← schema `marketing` ← `course_people` (بالعربية، آخر تسجيل لكل رقم وبريد)، ومنه Export to CSV. الجدول `course_registrations` يحفظ كل إرسال. إن زاد «مرات إرسال هذا الرقم» على 1 فراجع الجدول: إما صحّح الشخص بياناته، أو كتب غيره رقمه.

## 8. إيقاف التسجيل فوراً، أو الاشتباه بتسرّب كلمة المرور
```sql
revoke insert on marketing.course_registrations from marketing_writer;   -- يوقف حتى الاتصالات المفتوحة
alter role marketing_writer nologin;                                     -- يمنع اتصالات جديدة
select pg_terminate_backend(pid) from pg_stat_activity where usename = 'marketing_writer';   -- يطرد المفتوح منها، ومعه أي قفل يمسكه
```
- إن رُفض السطر الثالث: `grant marketing_writer to postgres;` ثم يُعاد. يُجرَّب مرة على مشروع التطوير قبل الافتتاح.
- إن تعذّر الدخول إلى القاعدة نفسها («out of shared memory»): Settings ← General ← Restart project، ثم الأوامر الثلاثة.
- إن استُخدم `grant` أعلاه: `revoke marketing_writer from postgres;` بعد الانتهاء.
- عند التسرّب، قبل إعادة الفتح: كلمة مرور جديدة (§2)، وإرجاع إعدادات الحساب التي قد يكون غيّرها من دخل به:
  ```sql
  alter role marketing_writer reset all;
  alter role marketing_writer set statement_timeout = '5s';
  alter role marketing_writer set idle_in_transaction_session_timeout = '5s';
  select oid from pg_largeobject_metadata where lomowner = 'marketing_writer'::regrole;   -- 0 صفوف
  ```
- إعادة الفتح: أمر `grant insert (…)` كما هو في الترحيل، ثم `alter role marketing_writer login;`.

**خطر باقٍ قبِله اختيار الـ schema:** من يحصل على كلمة المرور لا يصل إلى بيانات النظام، لكنه يستطيع إرهاق القاعدة كلها حتى تتوقف. لا يزيله إلا مشروع Supabase مستقل.

## 9. الخصوصية: حذف البيانات
حذف شخص طلب ذلك (تُحذف معه ملاحظة رسالته). **الرقم أرقام فقط برمز الدولة، والبريد بأحرف صغيرة**، وإلا فلا يُحذف شيء ولا يظهر خطأ؛ تأكد أن عدد الصفوف المحذوفة ليس 0:
```sql
delete from marketing.course_registrations where whatsapp = '…' or email = '…';
```
وتبقى نسخته في ملفات النسخ الأسبوعية حتى تنتهي (8 أسابيع)، وفي سجل Resend حسب مدته.
**مدة الحفظ (قرار المالك):** المقترح حذف الجدول كله بعد ستة أشهر من نهاية الدورة.
