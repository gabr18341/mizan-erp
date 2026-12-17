import { todayIso } from "@/lib/date/dates";
import "server-only";
import { getTranslations } from "next-intl/server";
import { hrService } from "@/features/hr/service";
import { platformService } from "@/features/platform/service";
import type { ShellData } from "@/types/platform";

/**
 * What the employee form offers: the branches the member covers, the active departments, and the company's members to link (a cashier
 * is an employee too, H2). The members list is read under RLS: a member who may not read it gets none, and the link stays as it is.
 */
export async function employeeFormData(companyId: string, shell: ShellData, keep: { departmentId?: string | null; memberId?: string | null } = {}) {
  const [tRoles, departments, members, zone] = await Promise.all([
    getTranslations("roles"), hrService.departments(companyId), platformService.listMembers(companyId).catch(() => []), hrService.companyZone(companyId),
  ]);
  const branches = shell.branches.filter((b) => b.isActive).map((b) => ({ value: b.id, label: b.nameAr }));
  return {
    branches,
    departments: departments.filter((d) => d.isActive || d.id === keep.departmentId).map((d) => ({ value: d.id, label: d.nameAr })),
    members: members.filter((m) => m.status !== "invited" || m.id === keep.memberId)
      .map((m) => ({ value: m.id, label: `${m.email ?? "—"} (${tRoles.has(m.role) ? tRoles(m.role) : m.role})` })),
    today: todayIso(zone),
  };
}
