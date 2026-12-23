import { getLocale, getTranslations } from "next-intl/server";
import { withReturn } from "@/lib/nav/return-path";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select, TextInput } from "@/components/ui/inputs";
import { Alert } from "@/components/ui/Alert";
import { Link } from "@/components/ui/Link";
import { Tag } from "@/components/ui/Tag";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { FilterBar, Stack } from "@/components/ui/layout";
import type { PartyCategory } from "@/types/party";
import type { CustomerListRow } from "@/types/sales";
import { money } from "./format";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { BalanceScope, BranchEmpty } from "@/components/BranchNote";
import type { BranchScope } from "@/lib/branch/list-scope";

export type CustomerFilters = { q: string; status: "active" | "inactive" | "all"; city: string; categoryId: string };

/**
 * «العملاء» (nav round N1): search by name, code or phone (M5: tax number and registration too), active / stopped, and the table (name links to the customer's page). The
 * balance column exists only when the page read the balances (sales.customers.view, report_ar_aging): a reader without it sees no figure.
 * «أضف عميلاً» in the header and in the empty state for a member who may add; the others are told who can.
 */
export async function CustomersList({ companyId, rows, more, filters, keep, balances, balancesCut, scope, canManage, back = null, categories, cities }: {
  companyId: string; rows: CustomerListRow[]; more: boolean; filters: CustomerFilters;
  /** query values kept by the filter form (the shell's branch) */
  keep: Record<string, string>;
  /** what each customer owes in his currency (absent = the reader may not see balances) */
  balances?: Map<string, number>;
  /** the aging read stopped at this many debtors (report_ar_aging's limit): said, so «—» is not read as "owes nothing" (review M3) */
  balancesCut?: number;
  /** the list is narrowed to the shell's branch: its empty state says so (rule R42) */
  scope?: BranchScope | null;
  canManage: boolean;
  /** T009: the customer categories by id for the column and the filter, the cities written before for the filter */
  categories: PartyCategory[]; cities: string[];
  /** the way back of a page opened by a fix link: each customer's page keeps it (nav N3) */
  back?: string | null;
}) {
  const t = await getTranslations("sales.customers");
  const base = `/${companyId}/sales/customers`;
  const addButton = canManage ? <Button variant="primary" icon="plus" href={hrefWithBranch(`${base}/new`, keep.branch ?? null)}>{t("add")}</Button> : null;
  const searching = filters.q !== "" || filters.status !== "active" || filters.city !== "" || filters.categoryId !== "";
  const en = (await getLocale()) === "en";
  const categoryName = new Map(categories.map((g) => [g.id, en && g.nameEn ? g.nameEn : g.nameAr]));
  const named = rows.filter((r) => !r.isCash);
  return (
    <Stack gap="lg">
      <Card>
        <Form key={`${filters.q}|${filters.status}|${filters.city}|${filters.categoryId}`} action={base}>
          {Object.entries(keep).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
          <FilterBar>
            <TextInput label={t("search")} name="q" type="search" defaultValue={filters.q} autoComplete="off" dir="auto" maxLength={100} />
            <Select label={t("status")} name="status" defaultValue={filters.status}
              options={[{ value: "active", label: t("statusActive") }, { value: "inactive", label: t("statusInactive") }, { value: "all", label: t("statusAll") }]} />
            <TextInput label={t("city")} name="city" defaultValue={filters.city} suggestions={cities} autoComplete="off" maxLength={100} />
            <Select label={t("category")} name="category" defaultValue={filters.categoryId}
              options={[{ value: "", label: t("categoryAll") }, ...categories.map((g) => ({ value: g.id, label: categoryName.get(g.id) ?? "" }))]} />
            <Button type="submit">{t("apply")}</Button>
          </FilterBar>
        </Form>
      </Card>
      {named.length === 0 && !searching ? (
        <BranchEmpty scope={scope} narrowed={(branch) => t("emptyBranch", { branch })} action={addButton}>{t("empty")}{canManage ? "" : ` ${t("whoAdds")}`}</BranchEmpty>
      ) : null}
      {balancesCut ? <Alert tone="info">{t("balancesCut", { count: balancesCut })}</Alert> : null}
      {rows.length === 0 && searching ? <BranchEmpty scope={scope} filtered>{t("emptySearch")}</BranchEmpty> : null}
      {balances && rows.length > 0 ? <BalanceScope scope={scope} /> : null}
      {rows.length > 0 ? (
        <DataTable label={t("title")} rows={rows} rowKey={(r) => r.id} rowAttrs={(r) => ({ "data-testid": `customer-${r.code}` })}
          rowState={(r) => (r.isActive ? undefined : "inactive")} columns={[
            { key: "name", header: t("name"), kind: "name", cell: (r) => <><Link href={hrefWithBranch(withReturn(`${base}/${r.id}`, back), keep.branch ?? null)}><bdi>{r.isCash ? `${r.name} · ${t("cash")}` : r.name}</bdi></Link>{scope && r.allBranches && !r.isCash ? <> <Tag>{t("branchesAll")}</Tag></> : null}</> },
            { key: "code", header: t("code"), cell: (r) => <bdi dir="ltr">{r.code}</bdi> },
            { key: "phone", header: t("phone"), cell: (r) => (r.phone ? <bdi dir="ltr">{r.phone}</bdi> : "—") },
            { key: "city", header: t("city"), hidden: !rows.some((r) => r.city), cell: (r) => (r.city ? <bdi>{r.city}</bdi> : "—") },
            { key: "category", header: t("category"), hidden: !rows.some((r) => r.categoryId), cell: (r) => (r.categoryId ? categoryName.get(r.categoryId) ?? "—" : "—") },
            // M5: the type and the tax number (the registration is searched, and shown on the customer's page)
            { key: "type", header: t("typeColumn"), cell: (r) => (r.customerType === "company" ? t("typeCompany") : t("typeIndividual")) },
            { key: "tax", header: t("taxNumber"), cell: (r) => (r.taxNumber ? <bdi dir="ltr">{r.taxNumber}</bdi> : "—") },
            { key: "currency", header: t("currency"), cell: (r) => <bdi dir="ltr">{r.currency}</bdi> },
            { key: "limit", header: t("creditLimit"), kind: "num", cell: (r) => (r.isCash ? "—" : r.creditLimit === null ? t("noLimit") : <bdi dir="ltr">{money(r.creditLimit, r.currency)}</bdi>) },
            ...(balances ? [{ key: "balance", header: t("balance"), kind: "num" as const, cell: (r: CustomerListRow) => {
              const b = balances.get(r.id);
              return b ? <bdi dir="ltr">{money(b, r.currency)}</bdi> : "—";
            } }] : []),
            { key: "state", header: t("state"), cell: (r) => <StatusBadge tone={r.isActive ? "posted" : "neutral"}>{r.isActive ? t("active") : t("inactive")}</StatusBadge> },
          ]} />
      ) : null}
      {more ? <Alert tone="info">{t("more", { count: rows.length })}</Alert> : null}
    </Stack>
  );
}
