import { useTranslations } from "next-intl";
import Link from "next/link";
import { Banner } from "@/components/ui/Banner";
import { fmt } from "./format";

type W = { code: string; balance?: number | string; side?: "debit" | "credit" };

/** OPENING_NOT_ZERO: 3214 still holds a balance; says how much, on which side, and links to the opening balances. */
export function OpeningWarning({ companyId, warnings }: { companyId: string; warnings: W[] | undefined }) {
  const t = useTranslations("accounting");
  const w = warnings?.find((x) => x.code === "OPENING_NOT_ZERO");
  if (!w) return null;
  const amount = `SDG ${fmt(String(w.balance ?? 0).replace("-", ""))}`;
  return (
    <Banner
      tone="warn"
      action={
        <Link className="mz-btn" href={`/${companyId}/accounting/opening`}>
          {t("openingWarningLink")}
        </Link>
      }
    >
      <span data-testid="opening-warning">
        {t("openingWarning", { amount, side: w.side ? t(`side.${w.side}`) : "" })}
      </span>
    </Banner>
  );
}
