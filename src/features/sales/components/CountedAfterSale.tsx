import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Link } from "@/components/ui/Link";

/**
 * The warning of a cancel when a count of the invoice's items was posted after the sale (T014-4, the owner's decision: warn, do not refuse): goods that never
 * left were counted, so the cancel adds them a second time.
 */
export async function CountedAfterSale({ counts, hrefOf }: { counts: { id: string; number: string }[]; /** null: he may not open counts */ hrefOf: ((id: string) => string) | null }) {
  if (counts.length === 0) return null;
  const t = await getTranslations("sales.invoice.cancel");
  return (
    <Alert tone="warning">
      <span data-testid="invoice-counted-after">{t("counted")}</span>
      {counts.map((k) => <span key={k.id}> {hrefOf ? <Link href={hrefOf(k.id)}><bdi dir="ltr">{k.number}</bdi></Link> : <bdi dir="ltr">{k.number}</bdi>}</span>)}
    </Alert>
  );
}
