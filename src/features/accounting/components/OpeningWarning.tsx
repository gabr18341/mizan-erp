import { useTranslations } from "next-intl";
import Link from "next/link";
import { Banner } from "@/components/ui/Banner";
import { fmt } from "./format";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

type W = { code: string; balance?: number | string; side?: "debit" | "credit" };

const KINDS = {
  // 3214 still holds a balance: fix the opening balances.
  OPENING_NOT_ZERO: { text: "openingWarning", link: "openingWarningLink", path: "accounting/opening", testId: "opening-warning" },
  // 1155 is not zero for the whole company: reconcile the branches.
  INTERBRANCH_NOT_ZERO: { text: "interbranchWarning", link: "interbranchWarningLink", path: "accounting/reports/interbranch", testId: "interbranch-warning" },
} as const;

/** One warn Banner per known report warning, with the amount, the side and a link to where it is fixed. */
export function ReportWarnings({ companyId, warnings, only }: {
  companyId: string;
  warnings: W[] | undefined;
  only?: (keyof typeof KINDS)[];
}) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("accounting");
  const shown = (warnings ?? []).filter((w): w is W & { code: keyof typeof KINDS } =>
    w.code in KINDS && (!only || only.includes(w.code as keyof typeof KINDS)));
  if (!shown.length) return null;
  return (
    <>
      {shown.map((w) => {
        const k = KINDS[w.code];
        const amount = `SDG ${fmt(String(w.balance ?? 0).replace("-", ""))}`;
        return (
          <Banner key={w.code} tone="warn" action={<Link className="mz-btn" href={keepBranch(`/${companyId}/${k.path}`)}>{t(k.link)}</Link>}>
            <span data-testid={k.testId}>{t(k.text, { amount, side: w.side ? t(`side.${w.side}`) : "" })}</span>
          </Banner>
        );
      })}
    </>
  );
}

/** OPENING_NOT_ZERO only (opening balances screen). */
export function OpeningWarning({ companyId, warnings }: { companyId: string; warnings: W[] | undefined }) {
  return <ReportWarnings companyId={companyId} warnings={warnings} only={["OPENING_NOT_ZERO"]} />;
}

/** «افحص» passed: the difference that goes to 3214, as money (opening balances screen; loaded with this module after the check). */
export function OpeningChecked({ difference }: { difference: string }) {
  const t = useTranslations("accounting.opening");
  return <Banner tone="info">{t("valid", { difference: `SDG ${fmt(difference)}` })}</Banner>;
}
