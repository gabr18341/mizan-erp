import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Banner } from "@/components/ui/Banner";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { OpeningBalances } from "@/features/accounting/components/OpeningBalances";
import { today } from "@/features/accounting/components/format";
import { findPreviousIncomplete } from "@/features/accounting/components/opening-import";
import { OPENING_BLOCKED_KEYS } from "@/features/accounting/components/system-keys";
import { accountingService } from "@/features/accounting/service";
import { getShell } from "../../shell-data";
import { RouteSkeleton } from "@/components/Loaders";

export default function Page({ params }: PageProps<"/[companyId]/accounting/opening">) {
  return (
    <Suspense fallback={<RouteSkeleton variant="list" />}>
      <Body params={params} />
    </Suspense>
  );
}

async function Body({ params }: { params: Promise<{ companyId: string }> }) {
  const { companyId } = await params;
  const shell = await getShell(companyId);
  if (!shell?.can.opening) return <NoPermission />;
  const isOwner = shell.role === "owner";
  const [t, accounts, years, batches, restricted, te, mappings] = await Promise.all([
    getTranslations("accounting"), accountingService.listAccounts(companyId),
    accountingService.listFiscalYears(companyId), accountingService.listOpeningImportBatches(companyId),
    accountingService.openingToolsRestricted(companyId), getTranslations("errors"), accountingService.listMappings(companyId),
  ]);
  // the owner's undo is offered when the current fiscal year has posted opening entries
  const day = today();   // the company time zone, as the rest of the accounting UI
  const year = years.find((y) => y.startDate <= day && y.endDate >= day);
  const hasOpening = isOwner && !!year && (await accountingService.hasOpeningEntries(companyId, year.startDate, year.endDate));
  // T002C: an import of an earlier fiscal year that stopped before its last batch blocks any new opening
  const previousIncomplete = findPreviousIncomplete(batches, years, day);
  // opening_balances_* refuse these as rows (row error account/not_allowed); the screen flags them before sending.
  const blockedCodes = accounts
    .filter((a) => a.systemKey !== null && OPENING_BLOCKED_KEYS.has(a.systemKey))
    .map((a) => a.code);
  // control accounts (accounts.is_control) are refused as rows too (control_account); the screen says so before sending
  const controlCodes = accounts.filter((a) => a.isControl).map((a) => a.code);
  // which screen feeds each control account (review M9): the opening stock, the customers' pages, or (T005) the suppliers'
  const keyOf = new Map(mappings.map((m) => [m.accountId, m.key]));
  const controlFeeds = Object.fromEntries(accounts.filter((a) => a.isControl).map((a) => {
    const key = keyOf.get(a.id) ?? a.systemKey;
    return [a.code, key === "inventory" ? "stock" : key === "ap" || a.type === "liability" ? "suppliers" : "customers"] as const;
  }));
  return (
    <div className="mz-stack mz-stack--lg">
      <div>
        <Eyebrow>{t("eyebrow")}</Eyebrow>
        <h1 className="mz-h-page">{t("opening.title")}</h1>
      </div>
      {restricted ? (
        // Task CC: the company's opening data holds stock cost this caller may not see, so every opening tool is refused; said up front
        <Banner tone="warn">{te("costRestricted")}</Banner>
      ) : (
      <OpeningBalances companyId={companyId} blockedCodes={blockedCodes} controlCodes={controlCodes} controlFeeds={controlFeeds} isOwner={isOwner} hasOpening={hasOpening}
        previousIncomplete={previousIncomplete}
        batchSize={e2eBatchSize()} />
      )}
    </div>
  );
}

/**
 * Test hook only: the e2e server (MIZAN_DESIGN_PREVIEW=1) may set MIZAN_E2E_OPENING_BATCH_SIZE to split a short list
 * into several batches. Ignored anywhere else; no user-visible setting.
 */
function e2eBatchSize(): number | undefined {
  if (process.env.MIZAN_DESIGN_PREVIEW !== "1") return undefined;
  const n = Number(process.env.MIZAN_E2E_OPENING_BATCH_SIZE);
  return Number.isInteger(n) && n >= 1 && n <= 900 ? n : undefined;
}
