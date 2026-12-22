import { getLocale, getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { EmptyState } from "@/components/ui/states";
import type { BranchScope } from "@/lib/branch/list-scope";

const nameOf = (b: { nameAr: string; nameEn?: string | null }, locale: string) => (locale === "en" && b.nameEn ? b.nameEn : b.nameAr);

/**
 * A list narrowed to the shell's branch says so in one line, with the way to the same list in all his branches (R42). Nothing when no branch
 * is chosen. `children`: a page's own sentence instead of the shared one; `landed`: the branch of a draft he was brought here to find, when
 * it is another. A server component: no client weight.
 */
export async function BranchNote({ scope, landed, children }: { scope: BranchScope | null; landed?: { nameAr: string; nameEn?: string | null }; children?: ReactNode }) {
  if (!scope) return null;
  const [t, locale] = await Promise.all([getTranslations("branchScope"), getLocale()]);
  return (
    <Alert tone="info" action={<Link href={scope.allHref} tap>{t(`show.${scope.every}`)}</Link>}>
      {children ?? <span data-testid="branch-note">{t("note", { branch: nameOf(scope, locale) })}{landed ? ` ${t("landed", { branch: nameOf(landed, locale) })}` : ""}</span>}
    </Alert>
  );
}

/**
 * The empty state of such a list. Narrowed, it never reads as «does not exist»: it names the branch and offers the same search in all his
 * branches; otherwise it is the page's own sentence (`children`). `action` = what the page offers next.
 */
export async function BranchEmpty({ scope, filtered = false, narrowed, action, children }: {
  scope: BranchScope | null | undefined; filtered?: boolean; action?: ReactNode; children: ReactNode;
  /** the page's own words for the narrowed state, when «nothing here» is not exact */
  narrowed?: (branch: string) => string;
}) {
  if (!scope) return <EmptyState action={action}>{children}</EmptyState>;
  const [t, locale] = await Promise.all([getTranslations("branchScope"), getLocale()]);
  return (
    <EmptyState action={<><div><Button href={scope.allHref}>{t(`search.${scope.every}`)}</Button></div>{action}</>}>
      <span data-testid="branch-empty">{narrowed?.(nameOf(scope, locale)) ?? t(filtered ? "emptyFiltered" : "empty", { branch: nameOf(scope, locale) })}</span>
    </EmptyState>
  );
}

/** Beside a list whose balances cover all his branches while its rows follow the shell's. */
export async function BalanceScope({ scope }: { scope: BranchScope | null | undefined }) {
  if (!scope) return null;
  const [t, locale] = await Promise.all([getTranslations("branchScope"), getLocale()]);
  return <Alert tone="info">{t(`balance.${scope.every}`, { branch: nameOf(scope, locale) })}</Alert>;
}
