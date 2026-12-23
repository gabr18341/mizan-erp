import { getLocale, getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { Form } from "@/components/ui/Form";
import { HiddenInput, TextInput } from "@/components/ui/inputs";
import { FilterBar } from "@/components/ui/layout";
import { EmptyState } from "@/components/ui/states";
import { VouchersManager } from "@/features/accounting/components/VouchersManager";
import { accountingService } from "@/features/accounting/service";
import { branchKeep, currentBranchId } from "@/lib/branch/current-branch";
import { byDocumentBranch, documentPlace } from "@/lib/branch/document-default";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";
import { BranchEmpty, BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

export default function VouchersPage({ params, searchParams }: PageProps<"/[companyId]/accounting/vouchers">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Vouchers params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Vouchers({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const shell = await getShell(companyId);
  if (!shell?.can.vouchers) return <NoPermission />;
  const current = currentBranchId(sp, shell.branches);
  const q = typeof sp.q === "string" ? sp.q.slice(0, 100).trim() : "";
  const [t, vouchers, boxes, accounts] = await Promise.all([
    getTranslations("accounting"),
    accountingService.listVouchers(companyId, current, { q }),
    accountingService.listCashAccounts(companyId),
    accountingService.listAccounts(companyId),
  ]);
  const scope = branchScope(shell, sp, `/${companyId}/accounting/vouchers`);
  const place = documentPlace(shell.branches, current, await getLocale());
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("vouchers.title")}</h1>
      </div>
      <BranchNote scope={scope} />
      <Card>
        <Form key={q} action={`/${companyId}/accounting/vouchers`}>
          {Object.entries(branchKeep(current)).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
          <FilterBar>
            <TextInput label={t("vouchers.search")} name="q" type="search" defaultValue={q} autoComplete="off" dir="auto" maxLength={100} />
            <Button type="submit">{t("vouchers.find")}</Button>
          </FilterBar>
        </Form>
      </Card>
      <VouchersManager scope={scope} empty={q ? <EmptyState>{t("vouchers.emptySearch")}</EmptyState> : scope ? <BranchEmpty scope={scope}>{null}</BranchEmpty> : undefined} companyId={companyId} vouchers={vouchers} boxes={byDocumentBranch(boxes, (b) => b.branchId, shell.branches, current)} place={place} accounts={accounts} canPost={shell.can.vouchers} />
    </div>
  );
}
