# الموقع التسويقي لميزان

مشروع Next.js مستقل عن التطبيق، يُنشر على مشروع Vercel خاص به (Root Directory = `marketing/landing`) على النطاق الرئيسي `mizan-erp-sd.com`. التطبيق نفسه يبقى في جذر المستودع.

## الصفحات

| المسار | المحتوى |
|---|---|
| `/` | الصفحة بالعربية (`/ar` يُحوَّل إليه تحويلًا دائمًا) |
| `/en` | الصفحة بالإنجليزية |
| `/robots.txt` و`/sitemap.xml` | للفهرسة، مع روابط اللغتين |

الصفحتان تُولَّدان ثابتتين وقت البناء (SSG). زر اللغة رابط عادي بين `/` و`/en`، فيعمل من دون JavaScript.

## البنية

- `src/i18n/strings.ts`: كل نصوص الصفحة بالعربية والإنجليزية. يرفض TypeScript أي مفتاح عربي ليس له مقابل إنجليزي.
- `src/i18n/dictionaries.ts`: اللغات، والنصوص التي هي قوائم أو جمل للروابط (القطاعات، رسالة واتساب، قيود الميزان).
- `src/components/`: كل قسم من الصفحة في مكوّن خادم مستقل.
- `src/components/landing-effects.tsx`: المكوّن الوحيد الذي يعمل في المتصفح، ويتولى الحركة (GSAP وScrollTrigger وLenis) وزر الفوترة الشهرية والسنوية. الصفحة مكتملة من دونه، فهو يضيف الحركة فقط. ويحترم خيار تقليل الحركة في النظام.
- `src/lib/demo.ts`: الأرقام التوضيحية في المشاهد (سعر الصرف، تذاكر نقطة البيع).
- `src/app/fonts.ts`: خطا Alexandria وIBM Plex Sans Arabic مستضافان ذاتيًا من حزم Fontsource، فلا يعتمد البناء على الوصول إلى Google Fonts.

## الإعدادات

تُقرأ وقت البناء، وقيمها الافتراضية في `src/lib/site.ts`. لتغيير أي قيمة اضبطها في متغيرات بيئة مشروع Vercel ثم أعد النشر:

| المتغير | الاستخدام | القيمة الافتراضية |
|---|---|---|
| `SITE_URL` | الرابط الأساسي (canonical)، وخريطة الموقع، ومعاينات المشاركة | `https://mizan-erp-sd.com` |
| `SIGNUP_URL` | أزرار «ابدأ مجاناً» | `https://mizan-erp-chi.vercel.app/signup` |
| `WHATSAPP_NUMBER` | أزرار واتساب، بصيغة دولية (أي رمز غير رقمي يُتجاهل) | `966565950609` |

بعد ربط التطبيق بـ `app.mizan-erp-sd.com` اضبط `SIGNUP_URL=https://app.mizan-erp-sd.com/signup`.

## التشغيل محليًا

```bash
cd marketing/landing
npm ci
npm run dev        # http://localhost:3000
npm run typecheck
npm run build
```

يستخدم المشروع npm وملف `package-lock.json` الخاص به، وليس pnpm الخاص بالتطبيق. ويثبّت `next.config.ts` جذر Turbopack على هذا المجلد، وإلا اعتُبر ملف القفل في جذر المستودع هو الجذر، ودخل `src/` الخاص بالتطبيق في البناء.

## إعداد مشروع Vercel

- Root Directory: `marketing/landing`
- Framework: Next.js، والأوامر الافتراضية (يُكتشف npm من ملف القفل)
- Production Branch: `main`

يتحقق CI من هذا المشروع في مهمة `landing`، وتشمل `npm ci` والتحقق من الأنواع والبناء.
