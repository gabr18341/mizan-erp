import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { Card } from "@/components/ui/Card";
import { CheckEmailPanel } from "@/features/platform/components/CheckEmailPanel";
import { safeNext } from "@/lib/actions/safe-next";

export default function CheckEmailPage({ searchParams }: PageProps<"/check-email">) {
  return (
    <Suspense fallback={null}>
      <CheckEmail searchParams={searchParams} />
    </Suspense>
  );
}

async function CheckEmail({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const params = await searchParams;
  const first = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);
  const email = first(params.email)?.trim().slice(0, 254) || null;
  const next = safeNext(first(params.next));
  const t = await getTranslations("auth.checkEmail");
  return (
    <Card>
      <div className="mz-stack">
        <h1 className="mz-h-page">{t("title")}</h1>
        <CheckEmailPanel email={email} next={next} />
      </div>
    </Card>
  );
}
