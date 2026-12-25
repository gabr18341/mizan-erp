import { notFound } from "next/navigation";
import type { ReactNode } from "react";
import { NoPermission } from "@/components/NoPermission";
import type { Letterhead } from "@/components/print-letterhead";
import type { SlipCtx } from "@/features/inventory/components/slips/slip-words";
import { stockService } from "@/features/inventory/service";
import { parseSlipId } from "@/lib/inventory/slips";
import type { SlipRow } from "@/types/slip";
import { companyLetterhead } from "../../../print-letterhead";
import { slipCtx } from "../../slips-ctx";
import { refused } from "../../voucher-pages-common";

type Read = { slip: null; refusal: ReactNode } | { ctx: SlipCtx; slip: SlipRow; letterhead: Letterhead };

/** One slip with its lines and the company's letterhead, for its page and its print page; `refusal` = what the page shows instead. */
export async function readSlipPage(companyId: string, id: string, sp: Record<string, string | string[] | undefined>): Promise<Read> {
  const loaded = await slipCtx(companyId, sp);
  if (!loaded) return { slip: null, refusal: <NoPermission /> };
  const key = parseSlipId(id);
  if (!key) notFound();
  const [res, letterhead] = await Promise.all([stockService.slip(companyId, key), companyLetterhead(companyId)]);
  if (!res.ok) return { slip: null, refusal: refused(res) };
  return { ctx: loaded.ctx, slip: res.data, letterhead };
}
