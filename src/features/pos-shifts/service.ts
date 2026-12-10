import "server-only";
import { posReviewRepo } from "@/features/pos-review/repository";
import { withServerFigures, zOf } from "./model";
import type { ShiftCursor, ShiftRow, ShiftZ } from "./model";
import { posShiftsRepo } from "./repository";

export const posShiftsService = {
  currentUserId: posShiftsRepo.currentUserId,
  async list(companyId: string, branchId: string | null, before: ShiftCursor | null = null): Promise<ShiftRow[]> {
    return withServerFigures(await posShiftsRepo.list(companyId, branchId, before), (id) => posShiftsRepo.z(companyId, id));
  },
  /** the members as the POS review board names them (e-mail, else the role) */
  people: posReviewRepo.people,
  /** the Z / X report of a shift, or null when report_shift_z answers NOT_FOUND (not the reader's, or no such shift) */
  async z(companyId: string, shiftId: string): Promise<{ z: ShiftZ; closedByMemberId: string | null; terminal: string | null } | null> {
    const [res, extra] = await Promise.all([posShiftsRepo.z(companyId, shiftId), posShiftsRepo.extra(companyId, shiftId)]);
    if (!res.ok) {
      if (res.code === "NOT_FOUND") return null;
      throw new Error(`report_shift_z: ${res.code}`);
    }
    return { z: zOf(res.data as Record<string, unknown>), closedByMemberId: extra?.closedByMemberId ?? null, terminal: extra?.terminal ?? null };
  },
  close: posShiftsRepo.close,
};
