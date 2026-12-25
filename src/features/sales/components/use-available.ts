"use client";

import { useEffect, useRef, useState } from "react";

/**
 * What may be sold of each item in each warehouse (T012, /api/inventory/available: the balance less what is sold and not delivered), in the item's base
 * unit, by "item:warehouse". Asked again when a new pair appears; a failed read shows nothing (it is a hint, the post judges under its own locks).
 */
export function useAvailable(companyId: string, pairs: { itemId: string; warehouseId: string }[]): Map<string, string> {
  const [known, setKnown] = useState<Map<string, string>>(() => new Map());
  const asked = useRef(new Set<string>());
  const wanted = [...new Set(pairs.map((p) => `${p.itemId}:${p.warehouseId}`))].sort().join(",");
  useEffect(() => {
    const fresh = wanted.split(",").filter((k) => k && !k.endsWith(":") && !asked.current.has(k));
    if (fresh.length === 0) return;
    const seen = asked.current;
    const stop = new AbortController();
    const timer = window.setTimeout(() => {
      fresh.forEach((k) => seen.add(k));
      const of = (i: 0 | 1) => [...new Set(fresh.map((k) => k.split(":")[i]))].slice(0, i === 0 ? 200 : 20).join(",");
      void fetch(`/api/inventory/available?company=${companyId}&items=${of(0)}&warehouses=${of(1)}`, { signal: stop.signal })
        .then((r) => (r.ok ? r.json() : null))
        .then((r: { ok: boolean; data?: { itemId: string; warehouseId: string; available: string }[] } | null) => {
          if (r?.ok && r.data) setKnown((m) => new Map([...m, ...r.data!.map((x) => [`${x.itemId}:${x.warehouseId}`, x.available] as const)]));
        }).catch(() => fresh.forEach((k) => seen.delete(k)));
    }, 250);
    return () => { window.clearTimeout(timer); stop.abort(); };
  }, [companyId, wanted]);
  return known;
}
