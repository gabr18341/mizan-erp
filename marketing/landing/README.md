# صفحة التسويق — ميزان

صفحة HTML ثابتة، تُنشر على Vercel كمشروع مستقل عن التطبيق، مجلده الجذري (Root Directory) هذا المجلد، دون أي خطوة بناء.

الإعدادات موجودة في كائن `CONFIG` داخل `index.html`:
- `signupUrl`: رابط صفحة التسجيل في التطبيق. حالياً `https://mizan-erp-chi.vercel.app/signup`، ويصبح `https://app.<النطاق>/signup` بعد شراء النطاق.
- `whatsappNumber`: رقم واتساب المبيعات بصيغة دولية دون علامة +.
