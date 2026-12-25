import { notFound } from "next/navigation";
import { Suspense } from "react";
import type { ReactNode } from "react";
import { AppShell } from "@/components/AppShell";
import { DesignGate } from "@/components/DesignGate";
import { shellLogos } from "@/components/ShellLogos";
import { letterheadFrom } from "@/components/print-letterhead";
import { Stack } from "@/components/ui/layout";
import { DocumentSlips } from "@/features/inventory/components/slips/DocumentSlips";
import type { SlipCtx } from "@/features/inventory/components/slips/slip-words";
import { SlipPrintView, SlipView } from "@/features/inventory/components/slips/views-slip";
import { SlipListView } from "@/features/inventory/components/slips/views-slip-list";
import { WriteOffDocView } from "@/features/inventory/components/stock/views-writeoff-doc";
import { readSlips } from "@/features/inventory/slip-read";
import { todayIso } from "@/lib/date/dates";
import { currentBranchId } from "@/lib/branch/current-branch";
import { branchScope } from "@/lib/branch/list-scope";
import { slipQuery } from "@/lib/inventory/slips";
import type { ShellData } from "@/types/platform";
import { sampleRate } from "../../../accounting-sample";
import { sampleCompany, sampleLogo } from "../../../print-sample";
import { sampleShell } from "../../../sample";
import { SLIP_DOCS, documentSlips, noSlips, sampleSlip, sampleSlips, shiftSales } from "../../../slips-sample";
import { PREVIEW_TZ, ownerCtx, sampleNames, sampleWarehouses, sampleWriteOffPosted, storeCtx, storeWarehouses } from "../../../stock-sample";

/**
 * The stock slips on sample data (T011): list, empty, slip (a sale), shift, document, print. ?as=store: a storekeeper of one branch without
 * inventory.cost.view, who may open no sales or purchase document (their numbers are not links).
 */
export default function SlipsPreview({ params, searchParams }: PageProps<"/design/inventory/slips/[screen]">) {
  return <Suspense fallback={null}><DesignGate><Body params={params} searchParams={searchParams} /></DesignGate></Suspense>;
}

const NONE = Object.fromEntries(Object.keys(sampleShell.can).map((k) => [k, false])) as unknown as ShellData["can"];
const storeShell: ShellData = {
  ...sampleShell, role: "storekeeper", allBranches: false, branches: sampleShell.branches.filter((b) => storeCtx.accessible !== "all" && storeCtx.accessible.has(b.id)),
  can: { ...NONE, inventory: true, stockTransfer: true, stockCount: true, stockVoucher: true, stockVoucherPost: true },
};

async function Body({ params, searchParams }: { params: Promise<{ screen: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ screen }, sp] = await Promise.all([params, searchParams]);
  const store = sp.as === "store";
  const shell = store ? storeShell : sampleShell;
  const cost = !store;
  const base = store ? storeCtx : ownerCtx;
  const ctx: SlipCtx = { companyId: base.companyId, branch: currentBranchId(sp, shell.branches), branchNames: base.branchNames, can: shell.can, allBranches: shell.allBranches, me: base.me, people: sampleNames.people };
  const letterhead = await letterheadFrom(sampleCompany, sampleLogo);
  const one = (doc: string) => readSlips(sampleSlip(doc, cost)).rows[0];
  const asked = slipQuery(sp);
  const warehouses = (store ? storeWarehouses : sampleWarehouses).filter((w) => !ctx.branch || w.branchId === ctx.branch);
  const list = (rows: Parameters<typeof readSlips>[0]) => SlipListView({
    ctx, scope: branchScope(shell, sp, `/design/inventory/slips/${screen}`, ["warehouse", "after"]), list: readSlips(rows), filters: { ...asked, errors: {}, search: "" }, warehouses,
    members: [...new Map(Object.values(sampleNames.people).map((p) => [p.userId, p])).values()], nextHref: sp.more === "1" ? "?more=1" : null, firstHref: null,
  });
  const SCREENS: Record<string, () => ReactNode | Promise<ReactNode>> = {
    list: () => list(sampleSlips(cost, warehouses.map((w) => w.id), sp.more === "1")),
    empty: () => list(noSlips(cost)),
    slip: () => SlipView({ ctx, slip: one(SLIP_DOCS.sale), letterhead }),
    shift: () => SlipView({ ctx, slip: one(SLIP_DOCS.shift), letterhead, sales: { list: readSlips(shiftSales(cost)), nextHref: null, firstHref: null } }),
    print: () => SlipPrintView({ ctx, slip: one(SLIP_DOCS.sale), letterhead }),
    document: async () => (
      <Stack gap="lg">
        {await WriteOffDocView({ letterhead, ctx: { ...base, today: todayIso(PREVIEW_TZ) }, doc: sampleWriteOffPosted, names: sampleNames, warehouses: [], approvers: [] })}
        {/* a transfer's two slips, the fullest a document has */}
        <DocumentSlips companyId={ctx.companyId} branch={ctx.branch} slips={readSlips(documentSlips(SLIP_DOCS.transfer, cost)).rows} />
      </Stack>
    ),
  };
  const render = SCREENS[screen];
  if (!render) notFound();
  return <AppShell logos={shellLogos} data={shell} rate={sampleRate}>{await render()}</AppShell>;
}
