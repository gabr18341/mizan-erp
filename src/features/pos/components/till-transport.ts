// The till's upload transport (nav N4b round 1, C1): the sync worker names the account each request is meant for, and this passes it to
// the upload action, which refuses a request without it (any document) or under another session. One function, tested, so the wiring
// cannot silently drop the argument again.
import type { ActionResult } from "@/lib/actions/result";
import type { SyncBatch, SyncResponse } from "@/pos/protocol";

type SyncAction = (input: { companyId: string; terminalId: string; batch: SyncBatch; uploaderUserId?: string }) => Promise<ActionResult<SyncResponse>>;

export function tillSend(companyId: string, terminalId: string, action: SyncAction) {
  return (batch: SyncBatch, uploaderUserId?: string): Promise<ActionResult<SyncResponse>> =>
    action({ companyId, terminalId, batch, ...(uploaderUserId ? { uploaderUserId } : {}) });
}
