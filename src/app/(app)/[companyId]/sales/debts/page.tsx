import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { Alert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DownloadLink } from "@/components/ui/DownloadLink";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select, TextInput } from "@/components/ui/inputs";
import { FilterBar, NoPrint, Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { DebtsList } from "@/features/sales/components/DebtsList";
import { partiesService } from "@/features/parties/service";
import { salesService } from "@/features/sales/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import type { PartyCategory } from "@/types/party";
import { BRANCH_PARAM, currentBranchId, hrefWithBranch } from "@/lib/branch/current-branch";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function DebtsPage({ params, searchParams }: PageProps<"/[companyId]/sales/debts">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Debts params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Debts({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const [locale, t, te, shell] = await Promise.all([getLocale(), getTranslations("sales"), getTranslations("exports"), getShell(companyId)]);
  if (!shell?.can.customersView) return <NoPermission />;
  // the shell's branch narrows the list, as it narrows the bell's «الديون المتأخرة» that opens it (T007c). A reminder never quotes a branch's
  // part as the debt (he may have paid at another branch): it says the whole account, read beside it
  const branch = currentBranchId(sp, shell.branches);
  // T009: one city or one category of customers; the rows, their totals and the file follow it
  const of = { city: (typeof sp.city === "string" ? sp.city : "").trim().slice(0, 100), categoryId: z.uuid().safeParse(sp.category).data ?? "" };
  const [categories, cities, aging, whole, customers, templates] = await Promise.all([
    partiesService.categories(companyId, "customer"), salesService.customerCities(companyId), salesService.arAging(companyId, branch, undefined, of), branch ? salesService.arAging(companyId, null, 5000) : undefined, salesService.customers(companyId), salesService.whatsappTemplates(companyId)]);
  const scope = branchScope(shell, sp, `/${companyId}/sales/debts`);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={t("eyebrow")} title={t("debts.title")} intro={`${t("debts.intro")} ${t("debts.agingNote")}`}
        actions={aging ? <NoPrint><DownloadLink variant="button" href={`/api/sales/export/ar-aging?company=${companyId}&city=${encodeURIComponent(of.city)}&category=${of.categoryId}${branch ? `&branch=${branch}` : ""}`}>{te("download")}</DownloadLink></NoPrint> : undefined} />
      {branch ? <BranchNote scope={scope}>{t("debts.branchNote", { branch: branchName(shell.branches.find((b) => b.id === branch), locale), scope: t(shell.allBranches ? "debts.scopeAll" : "debts.scopeMine") })}</BranchNote> : null}
      <NoPrint>
        <Card>
          <Form key={`${of.city}|${of.categoryId}`} action={`/${companyId}/sales/debts`}>
            {branch ? <HiddenInput name={BRANCH_PARAM} value={branch} /> : null}
            <FilterBar>
              <TextInput label={t("customers.city")} name="city" defaultValue={of.city} suggestions={cities} autoComplete="off" maxLength={100} />
              <Select label={t("customers.category")} name="category" defaultValue={of.categoryId} options={[{ value: "", label: t("customers.categoryAll") }, ...categories.map((g) => ({ value: g.id, label: locale === "en" && g.nameEn ? g.nameEn : g.nameAr }))]} />
              <Button type="submit">{t("customers.apply")}</Button>
            </FilterBar>
          </Form>
        </Card>
      </NoPrint>
      {of.city || of.categoryId ? <Alert tone="info">{t("debts.filtered", { what: [of.city, nameOf(categories.find((g) => g.id === of.categoryId), locale)].filter(Boolean).join(" · ") })}</Alert> : null}
      {aging ? (
        <DebtsList scope={scope} reminderTemplate={templates.reminder} companyId={companyId} aging={aging} whole={whole} phones={new Map(customers.map((c) => [c.id, c]))} canCollect={shell.can.receiptPost}
          canManageCustomers={!!shell.can.customersManage} canLink={shell.allBranches} branch={branch} back={hrefWithBranch(`/${companyId}/sales/debts${of.city || of.categoryId ? `?city=${encodeURIComponent(of.city)}&category=${of.categoryId}` : ""}`, branch)} />
      ) : <PageState tone="error">{t("reports.failed")}</PageState>}
    </Stack>
  );
}

const nameOf = (g: PartyCategory | undefined, locale: string) => (locale === "en" && g?.nameEn ? g.nameEn : g?.nameAr ?? "");
const branchName = (b: { nameAr: string; nameEn?: string | null } | undefined, locale: string) => (locale === "en" && b?.nameEn ? b.nameEn : b?.nameAr ?? "");
