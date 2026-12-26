"use client";

import { useTranslations } from "next-intl";
import { WarningAlert } from "@/components/ui/Alert";
import { Link } from "@/components/ui/Link";
import { List, ListItem } from "@/components/ui/List";
import type { DuplicateIdentity } from "@/types/sales";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

/**
 * M5 (migration 20270121000005, decision E): the save went through, but another customer the user can see holds the same tax number or
 * commercial registration: each is named (a link to his page unless `links` is false, e.g. inside the sale form's quick add) so the user can
 * check whether it is the same buyer. Never a refusal: one company may have two accounts.
 */
export function DuplicateNotice({ companyId, duplicates, links = true }: { companyId: string; duplicates: readonly DuplicateIdentity[]; links?: boolean }) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("sales.customers.dup");
  return (
    <WarningAlert testId="customer-duplicates">
      {t("intro")}
      <List>
        {duplicates.map((d) => {
          const who = `«${d.customerName}» (${d.customerCode})`;
          return (
            <ListItem key={d.field}>
              {d.field === "tax_number" ? t("taxNumber") : t("commercialRegistration")}{" "}
              {links ? <Link href={keepBranch(`/${companyId}/sales/customers/${d.customerId}`)}><bdi>{who}</bdi></Link> : <bdi>{who}</bdi>}
              {d.count > 1 ? ` ${t("others", { count: d.count - 1 })}` : null}
            </ListItem>
          );
        })}
      </List>
    </WarningAlert>
  );
}
