import { getTranslations } from "next-intl/server";
import { notFound } from "next/navigation";
import { Suspense } from "react";
import { z } from "zod";
import { NoPermission } from "@/components/NoPermission";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { NoPrint } from "@/components/ui/layout";
import { PrintAction } from "@/components/ui/PrintAction";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { JournalEditor } from "@/features/accounting/components/JournalEditor";
import { JournalView } from "@/features/accounting/components/JournalView";
import { fmtDate } from "@/features/accounting/components/format-lite";
import { ReverseJournal } from "@/features/accounting/components/ReverseJournal";
import { accountingService } from "@/features/accounting/service";
import { DistributedNote } from "@/features/purchases/components/DistributedNote";
import { purchasesService } from "@/features/purchases/service";
import { getShell } from "../../../shell-data";
import { currentBranchId } from "@/lib/branch/current-branch";
import { companyLetterhead } from "../../../print-letterhead";
import { RouteSkeleton } from "@/components/Loaders";

export default function JournalPage({ params, searchParams }: PageProps<"/[companyId]/accounting/journals/[id]">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="detail" />}>
      <Journal params={params} searchParams={searchParams} />
    </Suspense>
  );
}

async function Journal({ params, searchParams }: { params: Promise<{ companyId: string; id: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { companyId, id } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.journal) return <NoPermission />;
  if (!z.uuid().safeParse(id).success) notFound();
  const [t, tp, entry, accounts, rate, letterhead] = await Promise.all([
    getTranslations("accounting"),
    getTranslations("printDoc"),
    accountingService.getJournal(companyId, id),
    accountingService.listAccounts(companyId),
    accountingService.currentRate(companyId),
    companyLetterhead(companyId),
  ]);
  if (!entry) notFound();
  // T013 PR 4a: what became of an import expense, only for who sees costs
  const imports = new Set(accounts.filter((a) => a.importBasis).map((a) => a.id));
  const spread = entry.status === "posted" && ["manual", "voucher", "purchase_expense"].includes(entry.sourceType) && shell.can.costView && (shell.can.purchaseInvoice || shell.can.purchaseOrder) && entry.lines.some((l) => imports.has(l.accountId))
    ? await purchasesService.entryDistributions(companyId, id) : null;
  const tone = entry.status === "posted" ? "posted" : entry.status === "draft" ? "draft" : "cancelled";
  return (
    <div className="mz-stack mz-stack--lg">
      <NoPrint>
      <div className="mz-row" style={{ justifyContent: "space-between" }}>
        <div>
          <Eyebrow>{t("journals.title")}</Eyebrow>
          <h1 className="mz-h-page">
            {t("journals.editTitle")} {entry.number ? <bdi dir="ltr" className="mz-code">{entry.number}</bdi> : null}
          </h1>
          <div className="mz-row">
            <StatusBadge tone={tone}>{t(`status.${entry.status}`)}</StatusBadge>
            <span className="mz-meta"><bdi dir="ltr">{fmtDate(entry.entryDate)}</bdi>{entry.description ? ` · ${entry.description}` : ""}</span>
          </div>
        </div>
        <div className="mz-row">
          {entry.status !== "draft" ? <PrintAction label={tp("print")} paper="a4" scope="document" running={[entry.status === "posted" ? null : t(`status.${entry.status}`), entry.number].filter(Boolean).join(" · ")} /> : null}
          {entry.status === "posted" && entry.sourceType === "manual" ? <ReverseJournal companyId={companyId} entryId={entry.id} /> : null}
        </div>
      </div>
      </NoPrint>
      {entry.status === "draft" ? (
        <JournalEditor companyId={companyId} accounts={accounts} branches={shell.branches.filter((b) => b.isActive)} rate={rate} initial={entry} />
      ) : (
        <>
          <NoPrint><p className="mz-body">{t("journals.readOnly")}</p>{spread ? <DistributedNote companyId={companyId} branch={currentBranchId(await searchParams, shell.branches)} of={spread} /> : null}</NoPrint>
          <JournalView entry={entry} accounts={accounts} branches={shell.branches} allBranches={shell.allBranches} letterhead={letterhead} />
        </>
      )}
    </div>
  );
}
