"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { ApprovalDialog } from "@/components/ui/ApprovalDialog";
import { Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { SaleApprover } from "@/types/sales";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { requestSaleApprovalAction, saleApproversAction } from "../actions";

/** What a refused post asks to be approved: the need, the context the token must carry (detail.context), and the sentence of the refusal. */
export type SaleApprovalNeed = { kind: "discount" | "credit"; /** T009: a price under the lowest one (with or without a discount): the same right and token, its own title */ minPrice?: boolean; context: { type: "sales_invoice"; id: string; reason: string }; why: string };

/**
 * The manager's PIN for one need of a sales invoice (approval_request_v2 bound to the refusal's context; E4-I1), then `onToken` posts
 * the same draft with it. The PIN lives only in the dialog's field: sent once, never kept or logged. The approvers are the members whose
 * role may approve on the invoice's branch (a hint; the RPC decides), the caller excluded.
 */
export function SaleApproval({ need, companyId, branchId, onToken, onClose }: {
  need: SaleApprovalNeed | null; companyId: string; branchId: string;
  /** Posts with the token; resolves with an error sentence to show, or null when the dialog may close. */
  onToken: (token: string) => Promise<string | null>;
  onClose: () => void;
}) {
  const t = useTranslations("sales.approval");
  const ta = useTranslations("inventory.stock.approval");
  const roles = useTranslations("roles");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const [approvers, setApprovers] = useState<SaleApprover[]>([]);
  const [approver, setApprover] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useErrorState<string | null>(null);
  const [pinError, setPinError] = useState<string | undefined>(undefined);
  const kind = need?.kind;

  useEffect(() => {
    if (!kind) return;
    let live = true;
    void saleApproversAction({ companyId, branchId, kind }).catch(() => null).then((res) => {
      if (!live) return;
      const list = res?.ok ? res.data : [];
      setApprovers(list);
      setApprover(list[0]?.memberId ?? "");
    });
    return () => { live = false; };
  }, [companyId, branchId, kind]);

  const approverName = (id: string) => {
    const a = approvers.find((x) => x.memberId === id);
    return a ? a.email ?? roles(a.role) : "";
  };

  async function approve(pin: string) {
    if (!need) return;
    setPending(true); setError(null); setPinError(undefined);
    try {
      const res = await requestSaleApprovalAction({ companyId, approverMemberId: approver, pin, context: need.context }).catch(() => undefined);
      if (!res) { setError(te("network")); return; }
      if (!res.ok) {
        const d = (res.detail ?? {}) as { locked_until?: string; reason?: string };
        if (res.code === "INVALID_APPROVER" && d.locked_until) setPinError(ta("locked", { time: new Date(d.locked_until).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" }) }));
        else if (res.code === "INVALID_APPROVER") setPinError(ta("wrongPin"));
        else setError(te.has(res.code) ? te(res.code) : te("UNKNOWN"));
        return;
      }
      const problem = await onToken(res.data.token);
      if (problem) setError(problem);
    } finally {
      setPending(false);
    }
  }

  return (
    <ApprovalDialog open={need !== null} title={need?.kind === "credit" ? t("creditTitle") : need?.minPrice ? t("minPriceTitle") : t("discountTitle")} description={need?.why}
      pinLabel={ta("pin")} requiredMessage={ta("required")} submitLabel={ta("submit")} cancelLabel={ta("cancel")}
      onApprove={approve} onClose={() => { setError(null); setPinError(undefined); onClose(); }} pending={pending} error={error} fieldError={pinError}
      stall={{ message: ui.stalled }}
      // a refused PIN may be an approver who never set one: HE sets it from his own account (nav N2 round 1, I-4: never a link here,
      // which would open the signed-in requester's own PIN page)
      pinHelp={pinError === ta("wrongPin") ? <Text variant="meta">{ta("approverSetsPin", { who: approverName(approver) || ta("approverGeneric") })}</Text> : undefined}
      approver={{
        label: ta("approver"), value: approver, onChange: setApprover, emptyMessage: t("none"), emptyAction: <FixLink fix={{ id: "roles" }} />,
        options: approvers.map((a) => ({ value: a.memberId, label: ta("approverLabel", { who: a.email ?? roles(a.role), role: roles(a.role) }) })),
      }} />
  );
}
