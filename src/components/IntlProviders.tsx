import { NextIntlClientProvider } from "next-intl";
import { getLocale } from "next-intl/server";
import type { ReactNode } from "react";
import { HtmlDirection } from "./HtmlDirection";
import { Providers } from "./Providers";

export async function IntlProviders({ children }: { children: ReactNode }) {
  const locale = await getLocale();
  return (
    <NextIntlClientProvider>
      <HtmlDirection locale={locale} />
      <Providers>{children}</Providers>
    </NextIntlClientProvider>
  );
}
