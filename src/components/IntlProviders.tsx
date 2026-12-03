import { NextIntlClientProvider } from "next-intl";
import { getLocale, getMessages } from "next-intl/server";
import type { ReactNode } from "react";
import { HtmlDirection } from "./HtmlDirection";
import { Providers } from "./Providers";

/** Message namespaces that stay on the server: sentences only a member with a permission may see (read there, passed as props). */
const SERVER_ONLY = new Set(["inventoryCost"]);

export async function IntlProviders({ children }: { children: ReactNode }) {
  const [locale, all] = await Promise.all([getLocale(), getMessages()]);
  const messages = Object.fromEntries(Object.entries(all).filter(([key]) => !SERVER_ONLY.has(key)));
  return (
    <NextIntlClientProvider messages={messages}>
      <HtmlDirection locale={locale} />
      <Providers>{children}</Providers>
    </NextIntlClientProvider>
  );
}
