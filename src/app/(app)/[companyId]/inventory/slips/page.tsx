import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { RouteSkeleton } from "@/components/Loaders";
import { NoPermission } from "@/components/NoPermission";
import { SlipListView } from "@/features/inventory/components/slips/views-slip-list";
import { askSlips, stockService } from "@/features/inventory/service";
import { errorMessage } from "@/lib/actions/error-message";
import { branchScope } from "@/lib/branch/list-scope";
import { encodeAfter, searchOf } from "@/lib/inventory/reports";
import type { SlipFilterKey } from "@/lib/inventory/slips";
import { slipCtx } from "../slips-ctx";

export default function Page({ params, searchParams }: PageProps<"/[companyId]/inventory/slips">) {
  return <Suspense fallback={<RouteSkeleton variant="list" />}><Body params={params} searchParams={searchParams} /></Suspense>;
}

const PAGE = 50;

async function Body({ params, searchParams }: { params: Promise<{ companyId: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const [{ companyId }, sp] = await Promise.all([params, searchParams]);
  const loaded = await slipCtx(companyId, sp);
  if (!loaded) return <NoPermission />;
  const { ctx, shell, people } = loaded;
  const [t, te, ask] = await Promise.all([getTranslations("inventory.slips.filters"), getTranslations("errors"), askSlips(companyId, sp, ctx.branch)]);
  const { query, raw, filtered, refused, warehouses } = ask;
  const errors: Partial<Record<SlipFilterKey | "after", string>> = Object.fromEntries(Object.entries(refused).map(([k, code]) => [k, t(code)]));
  const res = Object.keys(errors).length > 0 ? null : await stockService.slips(companyId, { ...ask.filters, limit: PAGE });
  const path = `/${companyId}/inventory/slips`;
  const list = res?.ok ? res.data : null;
  const newest = searchOf(sp, {}, ["after"]);
  return (
    <SlipListView ctx={ctx} scope={branchScope(shell, sp, path, ["warehouse", "after"])} list={list} problem={res && !res.ok ? errorMessage(te, res) ?? te("UNKNOWN") : null}
      filters={{ query, errors, raw, filtered, search: searchOf(sp) }} csvHref={res?.ok ? `/api/inventory/slips/export?${searchOf(sp, { company: companyId }, ["after"])}` : null} // branch-free: searchOf keeps every parameter of this address, the branch too
      warehouses={warehouses} members={people}
      nextHref={list?.next ? `${path}?${searchOf(sp, { after: encodeAfter(list.next) })}` : null} // branch-free: searchOf keeps every parameter of this address, the branch too
      firstHref={sp.after ? (newest ? `${path}?${newest}` : path) : null} // branch-free: as above
    />
  );
}
