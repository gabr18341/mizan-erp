// The till's upload transport (nav N4b round 1, C1): the sync worker names the account each request is meant for, and this passes it to
// the upload action, which refuses a request without it (any document) or under another session. One function, tested, so the wiring
// cannot silently drop the argument again.
import type { ActionResult } from "@/lib/actions/result";
import type { ThumbAnswer } from "@/lib/inventory/item-image";
import type { FetchThumbs } from "@/pos/item-thumbs";
import type { SyncBatch, SyncResponse } from "@/pos/protocol";

type SyncAction = (input: { companyId: string; terminalId: string; batch: SyncBatch; uploaderUserId?: string }) => Promise<ActionResult<SyncResponse>>;

export function tillSend(companyId: string, terminalId: string, action: SyncAction) {
  return (batch: SyncBatch, uploaderUserId?: string): Promise<ActionResult<SyncResponse>> =>
    action({ companyId, terminalId, batch, ...(uploaderUserId ? { uploaderUserId } : {}) });
}

type LogoAction = (companyId: string, path: string) => Promise<ActionResult<{ type: string; base64: string }>>;

/**
 * The till's logo download (T004 follow-ups Task 6): the action reads the object from company-logos with the member's session (no service
 * role) and returns its bytes; this hands them to syncLogo as a Blob. A refusal or a network failure throws: syncLogo keeps the last logo.
 */
export function tillLogo(companyId: string, action: LogoAction) {
  return async (path: string): Promise<Blob> => {
    const r = await action(companyId, path);
    if (!r.ok) throw new Error(r.code);
    const bin = atob(r.data.base64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i += 1) bytes[i] = bin.charCodeAt(i);
    return new Blob([bytes], { type: r.data.type });
  };
}

/** T009: the till's small item pictures, a few per request (/api/pos/item-thumbs); a refusal or a network failure throws, and the round ends. */
export function tillThumbs(companyId: string): FetchThumbs {
  return async (paths) => {
    const r = await fetch("/api/pos/item-thumbs", { method: "POST", headers: { "Content-Type": "application/json" }, credentials: "same-origin", cache: "no-store", priority: "low", body: JSON.stringify({ company: companyId, paths }) } as RequestInit);
    const b = (await r.json()) as { ok: boolean; code?: string; data?: ThumbAnswer[] };
    if (!b.ok || !b.data) throw new Error(b.code ?? "UNKNOWN");
    return b.data;
  };
}
