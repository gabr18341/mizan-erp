import { getTranslations } from "next-intl/server";
import type { ReactNode } from "react";
import { NoPermission } from "@/components/NoPermission";
import { Restricted } from "@/components/ui/Restricted";
import { hrSections } from "@/lib/nav/sections";
import type { ShellData, ShellPermissions } from "@/types/platform";
import { getShell } from "../shell-data";

/** Who can open an HR page: the sentence key under hr.who (carry 3: a direct link without the right says who can, never shows data). */
export type HrWho = "payroll" | "employees" | "advances" | "attendance" | "settings" | "reports";

/**
 * The shell of an HR page and its gate: `allowed` = the HR right(s) the page needs (the RPCs and RLS decide again). A member with no HR
 * right at all gets the no-permission page; one with another HR right (the branch manager on «الرواتب») gets the «من يستطيع» card.
 */
export async function hrShell(companyId: string, allowed: (c: ShellPermissions) => boolean, who: HrWho): Promise<{ shell: ShellData; refusal: null } | { shell: ShellData | null; refusal: ReactNode }> {
  const shell = await getShell(companyId);
  if (!shell || hrSections(companyId, shell.can).length === 0) return { shell, refusal: <NoPermission /> };
  if (!allowed(shell.can)) {
    const t = await getTranslations("hr.who");
    return { shell, refusal: <Restricted title={t(`${who}Title`)}>{t(who)}</Restricted> };
  }
  return { shell, refusal: null };
}
