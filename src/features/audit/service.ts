import "server-only";
import { platformRepo } from "@/features/platform/repository";
import type { Json } from "@/types/database";
import { auditPage } from "./model";
import { auditRefs } from "./operations";
import type { AuditNames, Operation } from "./operations";
import { auditRepo } from "./repository";

export const auditService = {
  /** one page of the log, or the RPC's refusal code (INSUFFICIENT_PERMISSION without audit.view, VALIDATION_FAILED for a bad filter) */
  async page(companyId: string, filters: Record<string, unknown>): Promise<{ ok: true; operations: Operation[]; next: { occurredAt: string; id: number } | null } | { ok: false; code: string }> {
    const res = await platformRepo.auditLogList(companyId, filters as Json);
    if (!res.ok) return { ok: false, code: res.code };
    return { ok: true, ...auditPage(res.data) };
  },
  /** what of a page's records the reader can read, and their names: one read per table, under his own rights */
  async names(companyId: string, operations: readonly Operation[]): Promise<AuditNames> {
    const byTable = Map.groupBy(auditRefs(operations), (r) => r.table);
    const [labels, rates] = await Promise.all([
      Promise.all([...byTable].map(async ([table, refs]) => auditRepo.labels(companyId, table, refs.map((r) => r.id)))),
      byTable.has("exchange_rates") ? auditRepo.ratesBefore(companyId) : new Map<string, string>(),
    ]);
    return { labels: new Map(labels.flat()), rates };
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
