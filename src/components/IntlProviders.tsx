import { NextIntlClientProvider } from "next-intl";
import { getLocale, getMessages } from "next-intl/server";
import type { ReactNode } from "react";
import { pageMessages } from "@/i18n/server-only";
import { HtmlDirection } from "./HtmlDirection";
import { Providers } from "./Providers";

export async function IntlProviders({ children }: { children: ReactNode }) {
  const [locale, all] = await Promise.all([getLocale(), getMessages()]);
  return (
    <NextIntlClientProvider messages={pageMessages(all)}>
      <HtmlDirection locale={locale} />
      <Providers>{children}</Providers>
    </NextIntlClientProvider>
  );
}
