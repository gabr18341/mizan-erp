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
إن كان آخر ترحيل على الإنتاج غير `20270131000005` فيُكتب رقمه في `--prev`. بصمة الترحيل (md5): `5fd51de4ee73139dfee3e3d29f0c5ead`.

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
بعلامة الاقتباس المفردة كما هنا: Supabase يخفي الكلمة في السجلات عند نجاح الأمر. **إن فشل الأمر فقد تبقى الكلمة ظاهرة في السجل، فولّد كلمة أخرى.**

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
| لكل زائر (عنوان الشبكة) | 60 في الساعة | `marketing.course_visitor_allowed` |
| لكل رقم واتساب، ولكل بريد | 3 في اليوم لكل منهما | مشغّل الجدول |
| الموقع كله | 300 في الساعة | مشغّل الجدول |
| رسائل التأكيد | 60 في اليوم | `marketing.course_mail_allowed` |

- عنوان الزائر لا يُحفظ: يصل إلى القاعدة رمز مشفّر يتغير كل يوم، وتُحذف الرموز الأقدم من يوم مع الإرسال التالي.
- حد الزائر واسع لأن كثيراً من هواتف السودان تخرج بعنوان واحد من شركة الاتصالات. يُرفع بترحيل صغير قبل حملة في جامعة واحدة.
- **يُتحقق قبل الافتتاح** أن `mizan-erp-sd.com` في Cloudflare بحالة DNS only (السحابة رمادية). لو كانت Proxied لظهر الزوار كلهم بعنوان Cloudflare وتقاسموا حداً واحداً.
- **جدار Vercel** (بموافقة المالك، مشروع `mizan-landing` ← Firewall ← Rules): قاعدة Rate Limit على المسار `/api/course` والطريقة POST، المفتاح IP، 60 طلباً في 10 دقائق، تبدأ بوضع Log ثم Deny. توقف السيل قبل الخادم وTurnstile. وحدها لا تكفي، لأن عدّادها لكل منطقة ونافذتها قصيرة.

## 6. رسالة التأكيد
تخرج بعد حفظ التسجيل بلغة النموذج، والرد عليها يصل إلى `info@mizan-erp-sd.com`. من دون متغيريها يُحفظ التسجيل ولا تخرج رسالة، والصفحة لا تقول إنها أُرسلت.

**السقف 60 رسالة في اليوم** (الدالة `marketing.course_mail_allowed()`): خطة Resend المجانية 100 رسالة يومياً لكل شيء، ومنها رموز دخول النظام ودعواته. بعد السقف تُحفظ التسجيلات بلا رسائل. قبل حملة إعلانية للدورة: ترقية خطة Resend، ثم ترحيل صغير يرفع الرقم.

## 7. الاطلاع على المسجّلين
Table Editor ← schema `marketing` ← `course_people` (بالعربية، آخر تسجيل لكل رقم)، ومنه Export to CSV. الجدول `course_registrations` يحفظ كل إرسال. إن زاد «عدد مرات الإرسال» على 1 فراجع الجدول: إما صحّح الشخص بياناته، أو كتب غيره رقمه.

## 8. إيقاف التسجيل فوراً
```sql
revoke insert on marketing.course_registrations from marketing_writer;   -- يوقف حتى الاتصالات المفتوحة
alter role marketing_writer nologin;                                     -- يمنع اتصالات جديدة
```
الأمر الثاني وحده لا يكفي: اتصال مفتوح قبله يستمر في الإضافة. لإعادة الفتح: أمر `grant insert (…)` كما هو في الترحيل، ثم `alter role marketing_writer login;`.

ولحذف بيانات شخص طلب ذلك: `delete from marketing.course_registrations where whatsapp = '…';`
