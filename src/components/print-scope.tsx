import { getLocale, getTranslations } from "next-intl/server";
import type { PrintTerm } from "@/components/ui/PrintDocument";
import { dayTime, isoToDisplay } from "@/lib/date/dates";

type Branches = readonly { id: string; nameAr: string; nameEn?: string | null }[];

/**
 * What a printed report covers, under its letterhead (PrintReportHeader `scope`): the branch ALWAYS (the chosen ones by name, every branch of
 * the company, or every branch of a member who does not work on all), the period or the day it is true for, the page's own terms, and when it
 * was printed. The dates are the ANSWER's (`from`, `to`, `asOf` as the report returned them), so a report opened without dates still says
 * which days it covers. `part`: the answer was cut or goes on on another page, so this paper does not hold every line.
 */
export async function reportScope({ shell, branchIds = [], from, to, asOf, extra = [], part = false, period = false }: {
  shell: { allBranches: boolean; branches: Branches }; branchIds?: readonly string[];
  from?: string | null; to?: string | null; asOf?: string | null; extra?: PrintTerm[]; part?: boolean;
  /** a statement: its two days as one row of its box */
  period?: boolean;
}): Promise<PrintTerm[]> {
  const [t, locale] = await Promise.all([getTranslations("printDoc"), getLocale()]);
  const name = (b: Branches[number]) => (locale === "en" && b.nameEn ? b.nameEn : b.nameAr);
  const day = (iso: string) => isoToDisplay(iso.slice(0, 10)) || iso;
  // a branch the member does not see stays as its id: never «all branches» for a report asked for one
  const chosen = branchIds.map((id) => { const b = shell.branches.find((x) => x.id === id); return b ? name(b) : id; });
  const branch = chosen.length > 0 ? chosen.join(locale === "en" ? ", " : "، ")
    : shell.allBranches ? t("allBranches") : shell.branches.length === 1 ? name(shell.branches[0]) : t("myBranches");
  return [
    { term: t("branch"), value: <bdi>{branch}</bdi>, testId: "print-branch" },
    ...(asOf ? [{ term: t("asOf"), value: <bdi dir="ltr">{day(asOf)}</bdi> }] : []),
    ...(period && from && to ? [{ term: t("period"), value: <bdi dir="ltr">{day(from)} — {day(to)}</bdi> }] : []),
    ...(from && !(period && to) ? [{ term: t("from"), value: <bdi dir="ltr">{day(from)}</bdi> }] : []),
    ...(to && !(period && from) ? [{ term: t("to"), value: <bdi dir="ltr">{day(to)}</bdi> }] : []),
    ...extra,
    ...(part ? [{ term: t("part"), value: t("partValue"), testId: "print-part" }] : []),
    { term: t("printedAt"), value: <bdi dir="ltr">{dayTime(new Date())}</bdi> },
  ];
}
