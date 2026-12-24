# T010 — ما يلزم المالك (مرة واحدة)

الترتيب: **الخطوات 1 و2 قبل النشر** (لا تضرّ البرنامج الحالي)، ثم الترحيل، ثم الدمج والنشر، ثم التجربة. لا شيء هنا ينفّذه الكود وحده.

## 1. قالب رسالة التأكيد في Supabase (مشروع الإنتاج)

لوحة التحكم ← Authentication ← Emails ← Templates ← **Confirm sign up**

1. العنوان (Subject) كما هو: `أكّد بريدك الإلكتروني في ميزان · Confirm your email`
2. في Message body (وضع Source) احذف القديم كله والصق النص الذي في آخر هذه الصفحة، ثم احفظ. هو نفسه ملف `supabase/templates/confirmation.html`.
3. لا تغيّر ما بين الأقواس `{{ … }}`. الجديد هو `{{ .Token }}`: الرمز الذي يكتبه المدعو في صفحة الدعوة. الزر والرابط يبقيان لصفحة التسجيل العادية.

**بلا هذه الخطوة** تصل رسالة بلا رمز، فلا يجد المدعو الجديد ما يكتبه (يبقى رابط الرسالة نفسها يعمل: يفتح الدعوة من المتصفح نفسه ويكمل).

## 2. إعدادان للفحص

لوحة التحكم ← Authentication ← Sign In / Providers ← **Email**

| الإعداد | القيمة | لماذا |
|---|---|---|
| Email OTP Length | **6** | الصفحة تقبل 6 أرقام فقط |
| Email OTP Expiration | **3600** ثانية (ساعة) | مدة الرمز. لا تزدها على ذلك |

وتأكد في الصفحة نفسها أن **Confirm email** مفعّل، و**Secure password change** مفعّل (هما كذلك منذ الإطلاق).

## 3. البريد في Vercel (لا جديد إن كانت مضبوطة)

رسالة الدعوة تخرج من التطبيق بالمتغيرين نفسيهما اللذين تستعملهما رسائل الاشتراك: `RESEND_API_KEY` (إرسال فقط) و`MIZAN_MAIL_FROM` (نطاق موثّق في Resend). إن غاب أحدهما
تبقى الدعوة قائمة وتظهر «تعذّر إرسال البريد» ويعمل الرابط المنسوخ.

- `MIZAN_MAIL_FROM` هو المرسل الذي يراه المدعو. الأفضل اسم وعنوان عامّان، مثل `ميزان <no-reply@auth.mizan-erp-sd.com>`، لا عنوان الفوترة.
- في Resend ← Domains ← النطاق المرسل: اترك **Click tracking** و**Open tracking** مغلقين. تتبّع النقر يمرّر رابط الدعوة على خادم آخر قبل صفحتنا.
- لا تضبط `RESEND_BASE_URL`: هو للاختبارات وحدها، والتطبيق يتجاهل أي قيمة ليست على الجهاز نفسه.

## 4. الترحيل

خمسة ملفات بالترتيب، **قبل** نشر الكود: `20270124000001` إلى `20270124000005`. البرنامج المنشور الآن يعمل عليها كما هو، والدعوات المفتوحة تبقى تعمل. الكود الجديد **لا** يعمل قبلها
(صفحة الدعوة تقول إن الرابط لم يُقرأ). تضيف 3 دوال عامة (200 ← 203)، وجدولًا واحدًا خاصًا، وخمسة أعمدة على `company_members` لا يقرؤها أحد مباشرة.

## 5. تجربة بعد النشر (5 دقائق)

1. من «المستخدمون» ادعُ بريدًا لك ليس له حساب. تظهر «أُرسل البريد».
2. افتح الرسالة من الهاتف واضغط «انضم إلى الشركة»: ترى الشركة والدور والبريد. اكتب اسمًا وكلمة مرور.
3. تصل رسالة ثانية فيها ستة أرقام. اكتبها: أنت داخل الشركة، بلا شاشة «أنشئ شركة».
4. عُد إلى «المستخدمون»: «قبل الدعوة في …» و«آخر دخول: …».

## نص القالب

```html
<!doctype html>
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
                <p style="margin:0 0 12px;font-size:16px;line-height:1.7;color:#2a4045;">إن طلبت منك الصفحة رمزاً، كما في صفحة الدعوة إلى شركة، فاكتب هذا الرمز فيها:</p>
                <p dir="ltr" style="margin:0 0 20px;padding:14px 12px;background:#eef5f5;border:1px solid #ddebec;font-size:32px;line-height:40px;font-weight:700;letter-spacing:8px;color:#0f3d3e;text-align:center;">{{ .Token }}</p>
                <p style="margin:0 0 20px;font-size:16px;line-height:1.7;color:#2a4045;">وإن أنشأت حسابك من صفحة التسجيل، فاضغط الزر لتأكيد بريدك وإكمال حسابك.</p>
                <table role="presentation" cellpadding="0" cellspacing="0" width="100%">
                  <tr>
                    <td align="center" style="border-radius:4px;background:#0f3d3e;">
                      <a href="{{ .SiteURL }}/auth/confirm?token_hash={{ .TokenHash }}&amp;type=signup&amp;next={{ .RedirectTo }}" style="display:block;padding:14px 24px;min-height:20px;font-size:16px;font-weight:600;line-height:20px;color:#ffffff;text-decoration:none;text-align:center;">أكّد البريد</a>
                    </td>
                  </tr>
                </table>
                <p style="margin:20px 0 0;font-size:13px;line-height:1.6;color:#4a6366;">الرمز لك وحدك، فلا ترسله إلى أحد. إذا لم تنشئ حساباً في ميزان، تجاهل هذه الرسالة ولن يتغير شيء.</p>
                <hr style="margin:20px 0;border:0;border-top:1px solid #e4dacb;" />
                <p dir="ltr" style="margin:0;font-size:13px;line-height:1.6;color:#4a6366;text-align:left;">If the page asks for a code, type the one above. If you signed up on the sign-up page, press the button. Never share the code. If you did not sign up, ignore this message.</p>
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
```
