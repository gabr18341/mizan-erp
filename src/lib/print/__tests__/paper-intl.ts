// The client side of next-intl in the drawn-paper tests. Apart from paper.ts, which itself needs the real next-intl: the replacement of that
// module may not import it. paper.ts fills `now`.
export const now = { translator: null as unknown as (ns?: string) => unknown, locale: () => "ar" };
export const intl = { useTranslations: (ns?: string) => now.translator(ns), useLocale: () => now.locale() };
