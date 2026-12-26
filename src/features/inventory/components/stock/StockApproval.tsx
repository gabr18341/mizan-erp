"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import type { ReactNode } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { ApprovalDialog } from "@/components/ui/ApprovalDialog";
import { Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ApproverOption } from "@/types/stock";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { requestApprovalAction } from "../../actions";
import { useDocErrors } from "./doc-client";
import { fmtTime } from "./stock-format";
import { approvalRefusal } from "./stock-model";

export type ApprovalContextInput =
  | { type: "stock_write_off"; id: string; reason: string }
  | { type: "stock_transfer"; id: string; reason: "transfer_shortage" };

/**
 * The approver's PIN for one document (approval_request_v2, bound to `context`), then `onToken` spends the token on the document's own
 * RPC. The PIN lives only in the dialog's field: it is sent once, never kept after the answer, never logged or put in a URL; a token
 * is never retried with another version (the caller reloads and asks again).
 */
export function StockApproval({ open, title, companyId, approvers, context, onToken, onClose, children }: {
  open: boolean; title: string; companyId: string; approvers: ApproverOption[]; context: ApprovalContextInput;
  /** Spends the token; resolves with an error sentence to show, or null when done. */
  onToken: (token: string) => Promise<string | null>;
  onClose: () => void; children: ReactNode;
}) {
  const ta = useTranslations("inventory.stock.approval");
  const roles = useTranslations("roles");
  const ui = useUiMessages();
  const docErrors = useDocErrors();
  const [approver, setApprover] = useState(approvers[0]?.memberId ?? "");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);
  const [pinError, setPinError] = useState<string | undefined>(undefined);

  const approverName = (id: string) => {
    const a = approvers.find((x) => x.memberId === id);
    return a ? a.email ?? roles(a.role) : "";
  };

  async function approve(pin: string) {
    setPending(true); setError(null); setPinError(undefined);
    try {
      const res = await requestApprovalAction({ companyId, approverMemberId: approver, pin, context }).catch(() => undefined);
      if (!res) { setError(docErrors(undefined, true).form); return; }
      if (!res.ok) {
        const why = approvalRefusal(res, "pin");
        if (why === "locked") setPinError(ta("locked", { time: fmtTime((res.detail as { locked_until?: string }).locked_until) }));
        else if (why === "wrongPin") setPinError(ta("wrongPin"));
        else setError(docErrors(res).form);
        return;
      }
      const problem = await onToken(res.data.token);
      if (problem) setError(problem);
    } finally {
      setPending(false);
    }
  }

  return (
    <ApprovalDialog open={open} title={title} pinLabel={ta("pin")} requiredMessage={ta("required")} submitLabel={ta("submit")} cancelLabel={ta("cancel")}
      onApprove={approve} onClose={() => { setError(null); setPinError(undefined); onClose(); }} pending={pending} error={error} fieldError={pinError}
      stall={{ message: ui.stalled }}
      // a refused PIN may be an approver who never set one: HE sets it from his own account (nav N2 round 1, I-4: never a link here,
      // which would open the signed-in requester's own PIN page)
      pinHelp={pinError === ta("wrongPin") ? <Text variant="meta">{ta("approverSetsPin", { who: approverName(approver) || ta("approverGeneric") })}</Text> : undefined}
      approver={{
        label: ta("approver"), value: approver, onChange: setApprover, emptyMessage: ta("none"), emptyAction: <FixLink fix={{ id: "roles" }} />,
        options: approvers.map((a) => ({ value: a.memberId, label: ta("approverLabel", { who: a.email ?? roles(a.role), role: roles(a.role) }) })),
      }}>
      {children}
    </ApprovalDialog>
  );
}
