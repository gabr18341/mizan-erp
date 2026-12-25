import { getTranslations } from "next-intl/server";
import { redirect } from "next/navigation";
import { Suspense } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Card } from "@/components/ui/Card";
import { Stack } from "@/components/ui/layout";
import { Heading } from "@/components/ui/text";
import { TwoStepGate } from "@/features/platform/components/TwoStep";
import { platformService } from "@/features/platform/service";
import { safeNext } from "@/lib/actions/safe-next";
import { closedHref } from "@/lib/actions/closed-session";

// T005 Task 13b: the second step after the password. src/proxy.ts sends here an aal1 session whose account has a verified authenticator;
// /admin sends here a platform admin its RPCs answered MFA_REQUIRED (with or without an authenticator: none => the setup).
// Not public: a signed-out visitor goes to /login first (the proxy).
export default function TwoStepPage({ searchParams }: PageProps<"/two-step">) {
  return (
    <Suspense fallback={<AuthLoader />}>
      <TwoStep searchParams={searchParams} />
    </Suspense>
  );
}

async function TwoStep({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const params = await searchParams;
  const raw = Array.isArray(params.next) ? params.next[0] : params.next;
  const next = safeNext(raw);
  const level = await platformService.sessionLevel();
  if (level === null) redirect(`/login?next=${encodeURIComponent(`/two-step${raw ? `?next=${encodeURIComponent(next)}` : ""}`)}`);
  // T010: closed elsewhere: there is no session left to take the second step in
  if (await platformService.sessionClosed()) redirect(closedHref(next));
  // already through the second step: nothing to ask
  if (level === "aal2") redirect(next);
  const t = await getTranslations("twoStep");
  return (
    <Card>
      <Stack>
        <Heading level="page">{t("title")}</Heading>
        <TwoStepGate next={next} admin={next === "/admin" || next.startsWith("/admin/")} />
      </Stack>
    </Card>
  );
}
