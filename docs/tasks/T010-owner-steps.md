# T010 — ما يلزم المالك (مرة واحدة)

الترتيب: **الخطوات 1 إلى 3 قبل النشر** (لا تضرّ البرنامج الحالي)، ثم الترحيل، ثم الدمج والنشر، ثم التجربة. لا شيء هنا ينفّذه الكود وحده.

كل من ينضم بدعوة، له حساب أو ليس له، يكتب رمزاً من 8 أرقام يصله على البريد المدعو. رسالة الرمز فيها الرمز وحده: لا زر ولا رابط، حتى لا يؤكد أحد بضغطة حساباً بدأه غيره.

## 1. قالبان في Supabase (مشروع الإنتاج)

لوحة التحكم ← Authentication ← Emails ← Templates. القالبان **لازمان معاً**:

| القالب، كما تسمّيه اللوحة | من يصله في صفحة الدعوة | العنوان (Subject) | النص |
|---|---|---|---|
| **Confirm sign up** | بريد جديد، أو حساب لم يُؤكَّد | كما هو: `أكّد بريدك الإلكتروني في ميزان · Confirm your email` | النص «أ» في آخر الصفحة (`supabase/templates/confirmation.html`) |
| **Magic link or OTP** (في بعض النسخ **Magic Link**) | **كل من له حساب مؤكد** | `رمزك في ميزان · Your Mizan code` | النص «ب» (`supabase/templates/magic_link.html`) |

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
| Confirm email | مفعّل | كما هو منذ الإطلاق |
| Secure password change | مفعّل | كما هو منذ الإطلاق |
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

ثمانية ملفات بالترتيب، **قبل** نشر الكود: `20270124000001` إلى `20270124000008`. البرنامج المنشور الآن يعمل عليها كما هو، والدعوات المفتوحة تبقى تعمل. الكود الجديد **لا** يعمل قبلها.
تضيف 5 دوال عامة (200 ← 205)، وجدولاً واحداً خاصاً، وخمسة أعمدة على `company_members` لا يقرؤها أحد مباشرة.

**انتبه: الملف السابع يضيف مشغّلين (triggers) على جدول Supabase نفسه `auth.users`:**

1. `mz_invited_password_unproved`: حين يُؤكَّد بريد له دعوة لم تُقبل ولم تُلغَ (ولو انتهت)، تُمحى كلمة المرور التي كُتبت قبل التأكيد، فيختار صاحب البريد كلمته. من سجّل من صفحة التسجيل وهو مدعو يُطلب منه أن يختار كلمته من جديد، والصفحة تقول لماذا.
2. `mz_invited_email_change`: يرفض نقل حساب إلى بريد له دعوة مفتوحة.

لا يمسّان بريداً بلا دعوة. **لا تحذفهما.** الصفحة تعمل بدونهما وينضم المدعو بكلمته، لكن من سجّل ببريد مدعو قبل صاحبه تبقى كلمته صالحة بعد أن يؤكد صاحب البريد الحساب من رسالة التسجيل، فيدخل حسابه. إن احتجت ذلك
لعطل طارئ فالأمر: `drop trigger mz_invited_password_unproved on auth.users; drop trigger mz_invited_email_change on auth.users;` ثم أعد إنشاءهما من آخر الملف السابع.

والملف **الثامن** يعيد تعريف `private.check_request` (تعمل قبل كل طلب): من قبل دعوة خلال آخر سبعة أيام يجب أن تكون جلسته قائمة. فمن كان داخلاً بالحساب قبل انضمام صاحبه الجديد يُمنع فوراً لا بعد ساعة.

## 6. تجربة بعد النشر (5 دقائق)

1. من «المستخدمون» ادعُ بريداً لك ليس له حساب. تظهر البطاقة تحت الزر: «أرسلنا رسالة الدعوة».
2. افتح الرسالة من الهاتف واضغط «انضم إلى الشركة»: ترى الشركة والدور والبريد. اضغط «أرسل لي الرمز».
3. تصل رسالة ثانية فيها 8 أرقام **ولا زر فيها ولا رابط**. اكتبها، ثم اسماً وكلمة مرور: أنت داخل الشركة، بلا شاشة «أنشئ شركة». إن رأيت زراً أو لم ترَ رمزاً فراجع الخطوتين 1 و3.
4. ادعُ بريداً آخر لك **له حساب** (هذا يجرّب القالب «ب»). بعد الرمز يطلب «كلمة مرورك، أو كلمة جديدة». اكتب كلمة **جديدة** وانضم، ثم تأكد من أمرين: كلمتك القديمة لم تعد تدخل، والمتصفح الذي كنت داخلاً منه من قبل خرج. (ومن يكتب كلمته نفسها تبقى له، ويخرج الحساب من بقية الأجهزة كذلك.)
5. عُد إلى «المستخدمون»: الاسم بجانب البريد، و«قبل الدعوة في …» و«آخر دخول: …».
6. ومن صفحة التسجيل العادية أنشئ حساباً ببريد ثالث: رسالته بزر «أكّد البريد» كما كانت.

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
