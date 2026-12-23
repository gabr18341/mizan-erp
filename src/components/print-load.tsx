import { Text } from "@/components/ui/text";
import type { Load, LoadTotal } from "@/lib/inventory/load-totals";

type Words = { weight: string; volume: string; kg: string; m3: string; partial: string };
const group = (s: string) => { const [i, f] = s.split("."); return i.replace(/\B(?=(\d{3})+(?!\d))/g, ",") + (f ? `.${f}` : ""); };

/** T009: the weight and volume rows of an order's and a transfer's paper; none where no item has them. */
export function loadRows(load: Load, w: Words) {
  const row = (term: string, v: LoadTotal | null, unit: string) => (v ? [{ term, value: (
    <><bdi>{`${group(v.total)} ${unit}`}</bdi>{v.partial ? <> <Text as="span" variant="meta">{w.partial}</Text></> : null}</>
  ) }] : []);
  return [...row(w.weight, load.weight, w.kg), ...row(w.volume, load.volume, w.m3)];
}
export const loadWords = (t: (k: "load.weight" | "load.volume" | "load.kg" | "load.m3" | "load.partial") => string): Words =>
  ({ weight: t("load.weight"), volume: t("load.volume"), kg: t("load.kg"), m3: t("load.m3"), partial: t("load.partial") });
