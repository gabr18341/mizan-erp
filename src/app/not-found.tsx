import type { Metadata } from "next";
import { getTranslations } from "next-intl/server";
import { NotFoundView } from "@/components/NotFoundView";

// Any unknown address, and notFound() outside a company. Next adds the 404 status and noindex.
export async function generateMetadata(): Promise<Metadata> {
  const t = await getTranslations("ui.notFound");
  return { title: t("metaTitle") };
}

export default function NotFound() {
  return <NotFoundView />;
}
