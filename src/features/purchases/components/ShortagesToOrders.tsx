"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FixLink } from "@/components/ui/FixLink";
import { Select } from "@/components/ui/inputs";
import { Actions, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { Heading, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { usePlace } from "@/lib/hooks/usePlace";
import type { ItemRef, ShortageResult } from "@/types/purchases";
import type { WarehouseRef } from "@/types/sales";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { itemFlagsAction, ordersFromShortagesAction } from "../actions";
import { purchaseErrorsOf } from "./purchase-errors";

/**
 * «حوّل النقص إلى أوامر» (PRD 05 §3, P26): for one warehouse, every item below its minimum goes on a draft order to its last supplier, one
 * order per supplier (purchase_order_from_shortages). What is not ordered is said by name: items with no earlier supplier (order them by
 * hand) and items already on an open order (a second press orders nothing twice, carry 3). T009: an item's preferred supplier comes before its last one, its
 * reorder quantity and purchase unit are used, and a short item that is not bought is named and ordered from no one.
 */
export function ShortagesToOrders({ companyId, warehouses, defaultWarehouseId, place, branch, initialWarehouse }: {
  companyId: string; warehouses: WarehouseRef[];
  /** R42: the shell's branch's warehouse, else the main one's */
  defaultWarehouseId: string;
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  /** the shell's current branch, kept by «order by hand» */
  branch: string | null;
  /** the warehouse a link names (the low-stock report's) */
  initialWarehouse?: string;
}) {
  const t = useTranslations("purchases.shortages");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const router = useRouter();
  const notify = useNotify();
  const at = usePlace(place);
  const busy = useRef(false);
  const [missing, setMissing] = useState(false);
  const [picked, setWarehouseId] = useState<string | null>(null);
  const warehouseId = picked ?? (warehouses.some((w) => w.id === initialWarehouse) ? initialWarehouse! : defaultWarehouseId);
  const [pending, setPending] = useState(false);
  const [result, setResult] = useState<(ShortageResult & { names: Map<string, ItemRef> }) | null>(null);
  const [error, setError] = useErrorState<{ text: string; refusal: Parameters<typeof FixLink>[0]["refusal"] } | null>(null);

  async function run() {
    if (busy.current) return;
    if (!warehouseId) return setMissing(true);
    busy.current = true;
    setPending(true);
    setError(null);
    setResult(null);
    const res = await ordersFromShortagesAction({ companyId, warehouseId }).catch(() => undefined);
    if (res?.ok) {
      const r = res.data as unknown as ShortageResult;
      const ids = [...r.unassigned, ...r.on_order, ...(r.not_purchasable ?? [])];
      const names = ids.length ? await itemFlagsAction({ companyId, itemIds: ids.slice(0, 200) }).catch(() => null) : null;
      setResult({ ...r, names: new Map((names?.ok ? names.data : []).map((i) => [i.id, i])) });
      if (r.orders.length) notify.success(t("made", { count: r.orders.length }));
      router.refresh();
    } else setError(res ? { text: purchaseErrorsOf(tp, te, res, {}).form ?? te("UNKNOWN"), refusal: res } : { text: te("network"), refusal: null });
    busy.current = false;
    setPending(false);
  }
  const name = (id: string) => result?.names.get(id)?.name ?? "";

  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        <Text variant="meta">{t("intro")}</Text>
        <Row>
          <Select label={t("warehouse")} value={warehouseId} onChange={(e) => { setMissing(false); setWarehouseId(e.target.value); }}
            error={missing && !warehouseId ? at.chooseWarehouse : undefined} hint={at.warehouseHint(warehouseId, warehouses)}
            options={[...(warehouseId ? [] : [{ value: "", label: at.chooseWarehouse }]), ...warehouses.map((w) => ({ value: w.id, label: at.label(w.name, w.branchId) }))]} />
        </Row>
        <Actions><Button variant="primary" icon="clipboard" pending={pending} pendingLabel={t("working")} disabled={warehouses.length === 0} onClick={() => void run()}>{t("run")}</Button></Actions>
        <ErrorAlert error={error?.text} refusal={error?.refusal} />
        {result ? (
          <Stack>
            {result.orders.length > 0 ? (
              <Text>
                <span data-testid="shortage-orders">{t("made", { count: result.orders.length })}</span>{" "}
                {result.orders.map((o) => <Link key={o.id} href={hrefWithBranch(`/${companyId}/purchases/orders/${o.id}`, branch)}><bdi dir="ltr">{o.number}</bdi></Link>)}
              </Text>
            ) : <Alert tone="info">{t("none")}</Alert>}
            {result.unassigned.length > 0 ? (
              <Alert tone="warning" action={<Button variant="ghost" href={hrefWithBranch(`/${companyId}/purchases/orders/new`, branch)}>{t("orderByHand")}</Button>}>
                {t("unassigned", { count: result.unassigned.length, items: result.unassigned.map(name).filter(Boolean).join("، ") })}
              </Alert>
            ) : null}
            {result.on_order.length > 0 ? <Alert tone="info">{t("onOrder", { count: result.on_order.length, items: result.on_order.map(name).filter(Boolean).join("، ") })}</Alert> : null}
            {result.not_purchasable?.length ? <Alert tone="info">{t("notPurchasable", { count: result.not_purchasable.length, items: result.not_purchasable.map(name).filter(Boolean).join("، ") })}</Alert> : null}
          </Stack>
        ) : null}
      </Stack>
    </Card>
  );
}
