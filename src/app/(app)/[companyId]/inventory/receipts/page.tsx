import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { errorMessage } from "@/lib/actions/error-message";
import { UnreceivedView } from "@/features/inventory/components/receipts/views-unreceived";
import { askUnreceived, stockService } from "@/features/inventory/service";
import { purchasesService } from "@/features/purchases/service";
import { branchScope } from "@/lib/branch/list-scope";
import { receiptsHref } from "@/lib/inventory/receipts";
import { encodeAfter, searchOf } from "@/lib/inventory/reports";
import { canReadGoodsReceipts } from "@/lib/nav/sections";
import { slipCtx } from "../slips-ctx";

/** «مشتريات لم تُستلم» (T013): every line of a posted purchase with something still to arrive, the oldest first; each leads to its receiving. */
export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/receipts">) {
  return <Suspense fallback={<RouteSkeleton variant="list" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

const PAGE = 100;

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await slipCtx(companyId, sp);
  if (!loaded || !canReadGoodsReceipts(loaded.shell.can)) return <NoPermission />;
  const { ctx, shell } = loaded;
  const [t, te, ask, suppliers] = await Promise.all([getTranslations("inventory.receipts.filters"), getTranslations("errors"), askUnreceived(companyId, sp, ctx.branch),
    shell.can.costView ? purchasesService.suppliers(companyId) : Promise.resolve([])]);
  const errors = Object.fromEntries(Object.entries(ask.refused).map(([k, code]) => [k, t(code)]));
  const res = Object.keys(errors).length > 0 ? null : await stockService.unreceived(companyId, { ...ask.filters, limit: PAGE });
  const path = receiptsHref(companyId);
  const list = res?.ok ? res.data : null;
  const newest = searchOf(sp, {}, ["after"]);
  return (
    <UnreceivedView ctx={ctx} scope={branchScope(shell, sp, path, ["warehouse", "after"])} list={list} problem={res && !res.ok ? errorMessage(te, res) ?? te("UNKNOWN") : null}
      filters={{ query: ask.query, errors, raw: ask.raw, filtered: ask.filtered, search: searchOf(sp) }} warehouses={ask.warehouses} suppliers={suppliers.map((c) => ({ id: c.id, name: c.name }))}
      csvHref={res?.ok ? `/api/inventory/receipts/export?${searchOf(sp, { company: companyId }, ["after"])}` : null} // branch-free: searchOf keeps every parameter of this address, the branch too
      nextHref={list?.next ? `${path}?${searchOf(sp, { after: encodeAfter(list.next) })}` : null} // branch-free: as above
      firstHref={sp.after ? (newest ? `${path}?${newest}` : path) : null} // branch-free: as above
    />
  );
}
