import "server-only";
import { alertsRepo } from "./repository";

/** The bell's service: one pass-through (the RPC authorizes, scopes and counts). Here for the actions -> service -> repository layering. */
export const alertsService = {
  currentUserId: () => alertsRepo.currentUserId(),
  counts: (companyId: string, branchId: string | null) => alertsRepo.counts(companyId, branchId),
};
