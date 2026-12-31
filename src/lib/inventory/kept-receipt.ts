// Reads back a receipt request kept in the tab (pending-receipt.ts), stands the form on it, and asks the server what became of it (T013). Loaded only when there is one.
import type { Recorded } from "@/lib/actions/recorded-read";
import type { ReceiptLoad, ReceiptNoteInput } from "@/types/receipt";
import { keptKeys, keyOf } from "./pending-receipt";
import type { KeptAt, PendingNote, Store } from "./pending-receipt";
import type { ReceiveForm } from "./receive-form";
import { firstPart } from "./receipts";
import type { ReceiptPart } from "./receipts";

const text = (v: unknown) => typeof v === "string";
/** Whole enough to be shown and sent, and what its key says; the server judges the rest, and its refusal removes it. */
function read(raw: string | null, key: string): PendingNote | null {
  try {
    const p = JSON.parse(raw!) as PendingNote, b = p.body;
    return typeof p.lost === "boolean" && keyOf(b) === key && text(b.requestId) && [b.noteDate, b.deliveredBy, b.notes].every((v) => v === undefined || text(v)) && b.lines.length > 0
      && b.lines.every((l) => [l.invoiceLineId, l.unitId, l.qty, l.batchNo ?? "", l.expiryDate ?? ""].every(text)) ? p : null;
  } catch {
    return null;
  }
}

/** This person's request for the warehouse (null = any of the purchase), and whether another person's may have been recorded there. What cannot be read is removed. */
export function findPending(store: Store, at: KeptAt): { mine: PendingNote | null; others: boolean } {
  const found: { mine: PendingNote | null; others: boolean } = { mine: null, others: false };
  try {
    for (const key of keptKeys(store, at)) {
      const p = read(store!.getItem(key), key);
      if (!p) store!.removeItem(key);
      else if (p.body.by !== at.userId) found.others ||= p.lost;
      else if (!found.mine?.lost) found.mine = p;
    }
  } catch { /* forbidden */ }
  return found;
}

/**
 * The form as a kept request left it: its quantities, whatever is left now. The server names only what is still to arrive, so a line, or the warehouse, that this very
 * request may have finished stands under `gone` until it is judged. `gone` null = the request recorded nothing: only what can still be received comes back.
 */
export function restored(load: ReceiptLoad, body: ReceiptNoteInput, gone: { nameAr: string; nameEn: string | null } | null): ReceiveForm | null {
  const id = body.warehouseId;
  const now = load.warehouses.find((x) => x.warehouseId === id) ?? (gone && { ...gone, warehouseId: id, earliestDate: null, lines: [] });
  if (!now) return null;
  const parts: Record<string, ReceiptPart[]> = Object.fromEntries(now.lines.map((l) => [l.invoiceLineId, []]));
  const lines = [...now.lines];
  body.lines.forEach((l, i) => {
    if (!parts[l.invoiceLineId]) {
      if (!gone) return;
      parts[l.invoiceLineId] = [];
      lines.push({ ...gone, invoiceLineId: l.invoiceLineId, lineNo: 0, itemId: "", code: "", unitId: l.unitId, units: [{ unitId: l.unitId, nameAr: "", nameEn: null, factor: "1", allowsFractions: true }],
        ordered: "", received: "", short: "0", remaining: "0", remainingBase: "0", trackBatches: !!l.batchNo });
    }
    parts[l.invoiceLineId].push({ key: `k${i}`, unitId: l.unitId, qty: l.qty, batchNo: l.batchNo ?? "", expiryDate: l.expiryDate ?? "" });
  });
  for (const l of now.lines) if (parts[l.invoiceLineId].length === 0) parts[l.invoiceLineId].push({ ...firstPart(l), qty: "" });
  return { chosen: id, opened: { [id]: { ...now, lines, parts } } };
}

type Ids = { companyId: string; invoiceId: string; requestId: string };
/** The note the request made; null = the server proved that there is none now; undefined = not known. */
export async function askKept(at: Ids, signal?: AbortSignal, send: typeof fetch = (...a) => fetch(...a)): Promise<Recorded | null | undefined> {
  try {
    const res = await send(`/api/inventory/receipts/request?company=${at.companyId}&invoice=${at.invoiceId}&request=${at.requestId}`, { credentials: "same-origin", cache: "no-store", signal });
    const said = res.ok ? ((await res.json()) as { ok?: boolean; data?: { recorded?: Recorded | null } } | null) : null;
    return said?.ok === true ? said.data?.recorded : undefined;
  } catch {
    return undefined;
  }
}
/**
 * Asks now, and again whenever the person comes back to the page, until it is known. Cut when the page is left: asked with a session that is over, the answer would take its
 * cookie away, and with it the one of a sign-in in another tab (session-ask.ts).
 */
export function watchKept(at: Ids, tell: (recorded: Recorded | null) => void, doc: Document = document, send?: typeof fetch): () => void {
  let going: AbortController | null = null, known = false;
  const stop = () => { going?.abort(); going = null; };
  const look = async () => {
    stop();
    if (known || doc.visibilityState !== "visible") return;
    const mine = (going = new AbortController());
    const was = await askKept(at, mine.signal, send);
    if (was === undefined || mine.signal.aborted) return;
    known = true;
    tell(was);
  };
  const turned = () => void look();
  void look();
  doc.addEventListener("visibilitychange", turned);
  return () => { known = true; stop(); doc.removeEventListener("visibilitychange", turned); };
}
