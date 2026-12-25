import "server-only";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { SyncResponse } from "@/pos/protocol";
import type { PosBootstrap, PosDelta } from "@/pos/types";
import type { PosPinResult } from "./schemas";
import { posRepo } from "./repository";

// The POS server calls are thin: pos_bootstrap / pos_delta / pos_sync do the work and the authorization (TRD 03 §7).
// This layer only gives the answers their device-side types.
export const posService = {
  currentUserId: () => posRepo.currentUserId(),
  sessionClosed: () => posRepo.sessionClosed(),
  bootstrap: (companyId: string, terminalId: string) =>
    posRepo.bootstrap(companyId, terminalId) as Promise<ActionResult<PosBootstrap>>,
  delta: (companyId: string, terminalId: string, since: string) =>
    posRepo.delta(companyId, terminalId, since) as Promise<ActionResult<PosDelta>>,
  sync: (companyId: string, terminalId: string, batch: Json) =>
    posRepo.sync(companyId, terminalId, batch) as Promise<ActionResult<SyncResponse>>,
  setPosPin: (companyId: string, pin: string | null, currentPin: string | null) =>
    posRepo.posPinSet(companyId, pin, currentPin) as Promise<ActionResult<PosPinResult>>,
};
