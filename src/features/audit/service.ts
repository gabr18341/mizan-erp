import "server-only";
import { platformRepo } from "@/features/platform/repository";
import type { Json } from "@/types/database";
import { auditPage } from "./model";
import type { AuditRow } from "./model";

export const auditService = {
  /** one page of the log, or the RPC's refusal code (INSUFFICIENT_PERMISSION without audit.view, VALIDATION_FAILED for a bad filter) */
  async page(companyId: string, filters: Record<string, unknown>): Promise<{ ok: true; rows: AuditRow[]; next: { occurredAt: string; id: number } | null } | { ok: false; code: string }> {
    const res = await platformRepo.auditLogList(companyId, filters as Json);
    if (!res.ok) return { ok: false, code: res.code };
    return { ok: true, ...auditPage(res.data) };
  },
  /** the members as the log names them: by member id and by user id (e-mail, else the role) */
  async people(companyId: string): Promise<{ byMember: Record<string, { email: string | null; role: string }>; byUser: Record<string, { email: string | null; role: string }> }> {
    const members = await platformRepo.listMembers(companyId);
    return {
      byMember: Object.fromEntries(members.map((m) => [m.id, { email: m.email, role: m.role }])),
      byUser: Object.fromEntries(members.filter((m) => m.userId).map((m) => [m.userId as string, { email: m.email, role: m.role }])),
    };
  },
};
