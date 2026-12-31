# إعداد نموذج دورة ERP في الموقع التسويقي

الترحيل: `supabase/migrations/20270201000001_marketing_course.sql`. لا يعدّل شيئاً قائماً، ويُنشئ `schema` اسمه `marketing` ودوراً اسمه `marketing_writer`.

**لا يُطبَّق قبل ترحيلات T013 الدفعة 2 الخمسة (`20270131*`)**: فحصها المسبق ينتظر السجل 152 وبصمات محددة. بعدها السجل 157، ويصير 158 بهذا الملف. وإن سبقه ترحيل آخر فالعدد يزيد بمقداره.
وكل بصمة مخطط تُؤخذ بعده تُحسب من جديد.

## 1. التطبيق على الإنتاج (بموافقة المالك)
```sql
-- قبل: null ثم 0
select to_regnamespace('marketing'), (select count(*) from pg_roles where rolname = 'marketing_writer');
```
يُطبَّق الملف كاملاً، ثم:
```sql
-- بعد: false, false, false
select has_schema_privilege('anon', 'marketing', 'usage'), has_schema_privilege('authenticated', 'marketing', 'usage'), has_table_privilege('marketing_writer', 'marketing.course_registrations', 'select');
-- 0 صفوف: لا دالة من النظام يستطيع الحساب استدعاءها
select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname in ('public', 'private', 'audit', 'auth', 'storage') and p.prorettype <> 'event_trigger'::regtype
   and has_schema_privilege('marketing_writer', n.oid, 'usage') and has_function_privilege('marketing_writer', p.oid, 'execute');
```
وفي Settings ← API ← Exposed schemas: `marketing` غير موجود، ولا يُضاف أبداً.

## 2. كلمة المرور (المالك بيده)
كلمة عشوائية من 32 حرفاً أو أكثر (حروف وأرقام فقط، حتى لا تحتاج ترميزاً في الرابط)، من مدير كلمات المرور. لا تُرسل في محادثة ولا تُكتب في المستودع.
```sql
alter role marketing_writer login password '…';
```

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

Production يشير إلى الإنتاج، وPreview إلى مشروع التطوير (بعد تطبيق الملف نفسه عليه). ثم يُعاد النشر، لأن مفتاح الموقع يُقرأ وقت البناء. من دونه تعرض الصفحة «التسجيل يفتح قريباً» مع زر واتساب.

## 5. رسالة التأكيد
تخرج بعد حفظ التسجيل بلغة النموذج، والرد عليها يصل إلى `info@mizan-erp-sd.com`. من دون متغيريها يُحفظ التسجيل ولا تخرج رسالة، والصفحة لا تقول إنها أُرسلت.

**السقف 60 رسالة في اليوم** (الدالة `marketing.course_mail_allowed()`): خطة Resend المجانية 100 رسالة يومياً لكل شيء، ومنها رموز دخول النظام ودعواته. بعد السقف تُحفظ التسجيلات بلا رسائل. قبل حملة إعلانية للدورة: ترقية خطة Resend، ثم ترحيل صغير يرفع الرقم.

## 6. الاطلاع على المسجّلين
Table Editor ← schema `marketing` ← `course_people` (بالعربية، آخر تسجيل لكل رقم)، ومنه Export to CSV. الجدول `course_registrations` يحفظ كل إرسال.

## 7. إيقاف التسجيل فوراً
```sql
alter role marketing_writer nologin;
```
ولحذف بيانات شخص طلب ذلك: `delete from marketing.course_registrations where whatsapp = '…';`
