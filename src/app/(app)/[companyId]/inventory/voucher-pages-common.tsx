import { notFound } from "next/navigation";
import { NoPermission } from "@/components/NoPermission";
import type { ActionResult } from "@/lib/actions/result";

// The three pages of a voucher direction (list, new, one voucher), shared by issue-vouchers/ and receipt-vouchers/. Reads go through the
// voucher RPCs, which scope the branches and give a cost only to a member who holds inventory.cost.view.
export type Sp = Record<string, string | string[] | undefined>;

/** A failed read: no permission / outside the branches show the no-access page, a missing voucher the not-found page; anything else is an error page (never a raw message). */
export function refused(res: ActionResult<unknown>): React.ReactNode {
  if (res.ok) return null;
  if (res.code === "NOT_FOUND") notFound();
  if (res.code === "INSUFFICIENT_PERMISSION" || res.code === "NOT_A_MEMBER" || res.code === "BRANCH_OUT_OF_SCOPE") return <NoPermission />;
  throw new Error(`voucher read failed: ${res.code}`);
}

