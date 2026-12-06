import type { Metadata } from "next";
import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { Alert } from "@/components/ui/Alert";
import { PaperFrame, Stack } from "@/components/ui/layout";
import { LoadingState } from "@/components/ui/states";
import { PageHeader } from "@/components/ui/text";
import { platformService } from "@/features/platform/service";
import { SharedDocumentView } from "@/features/sales/components/SharedDocumentView";

// A customer's document behind a secret link: never indexed (the X-Robots-Tag header says the same, security-headers.ts).
export async function generateMetadata(): Promise<Metadata> {
  const t = await getTranslations("share");
  return { title: t("metaTitle"), robots: { index: false, follow: false } };
}

/** Public share link (PRD 04 §6, TRD 08 §4): no session, the token alone names one document. */
export default function SharePage({ params, searchParams }: PageProps<"/share/[token]">) {
  return (
    <PaperFrame>
      <Suspense fallback={<Loading />}>
        <Shared params={params} searchParams={searchParams} />
      </Suspense>
    </PaperFrame>
  );
}

async function Loading() {
  const t = await getTranslations("share");
  return <LoadingState>{t("loading")}</LoadingState>;
}

// The token is a secret: it goes to the RPC only, never into a log or another link.
async function Shared({ params, searchParams }: { params: Promise<{ token: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ token }, sp] = await Promise.all([params, searchParams]);
  const [t, res] = await Promise.all([getTranslations("share"), platformService.publicDocument(token)]);
  if (res.ok) return <SharedDocumentView doc={res.data} both={sp.lang === "both"} />;
  const message = res.code === "NOT_FOUND" ? t("notFound") : res.code === "RATE_LIMITED" ? t("rateLimited") : t("failed");
  return (
    <Stack>
      <PageHeader title={res.code === "NOT_FOUND" ? t("notFoundTitle") : t("metaTitle")} />
      <Alert tone={res.code === "NOT_FOUND" ? "info" : "warning"}>{message}</Alert>
    </Stack>
  );
}
