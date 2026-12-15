"use client";

import { useTranslations } from "next-intl";
import { useParams, usePathname, useRouter } from "next/navigation";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { BrandLogo } from "./brand/BrandLogo";
import { NotFound } from "./ui/NotFound";

/**
 * The 404 page (app/not-found.tsx for any unknown address, [companyId]/not-found.tsx for notFound() inside a company). It reads no
 * data, so it is the same for a signed-in or signed-out visitor. Home is the current company when there is one, otherwise "/" (which
 * routes to login, onboarding or the first company). Back returns in history, or goes home when the page was opened directly.
 */
export function NotFoundView({ inset }: { inset?: boolean }) {
  const ui = useUiMessages();
  const brand = useTranslations("brand");
  const router = useRouter();
  const pathname = usePathname();
  const params = useParams<{ companyId?: string }>();
  const home = params?.companyId ? `/${params.companyId}` : "/";
  return (
    <NotFound
      messages={ui.notFound}
      homeHref={home}
      onBack={() => (window.history.length > 1 ? router.back() : router.push(home))}
      path={pathname}
      logo={inset ? undefined : <BrandLogo label={brand("name")} />}
      inset={inset}
    />
  );
}
