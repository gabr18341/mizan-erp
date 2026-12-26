"use client";

import { useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { Suspense, lazy, useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Row, Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { ActionResult } from "@/lib/actions/result";
import type { ApproverOption, Me } from "@/types/stock";
import { cancelAdjustmentAction, postAdjustmentAction, reverseAdjustmentAction } from "../../actions";
import { isConflict, useDocErrors, useIntentKey, useSayWarnings } from "./doc-client";
import { approvalRefusal, postPath, reversePath, writeOffContext } from "./stock-model";
import { useClearOnDateSaved, useDraftDirty, useReportDateRefusal } from "./draft-scope-ctx";
import { isolated } from "./stock-format";

// loaded on first need with React.lazy, not next/dynamic: next/dynamic adds its own loader (and the server's async-storage shims) to
// the page's first load; the dialog only ever renders after a click (fix wave 6 round 1, bundle budget)
const StockApproval = lazy(() => import("./StockApproval").then((m) => ({ default: m.StockApproval })));

const isStale = (r: ActionResult<unknown>) =>
  !r.ok && r.code === "VALIDATION_FAILED" && ((r.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors ?? []).some((e) => e.field === "version" && e.code === "stale");

/**
 * Draft: carry out (post) or cancel. Posted write-off: reverse (a separate reversal document). Who may carry out from their own session
 * (the owner, or an approver who is not a maker) is a hint from postPath/reversePath; anyone else asks an approver's PIN, bound to the
 * version shown with the lines (post-v<n>). A refusal because the draft changed reloads the page and asks again; a token is never
 * retried with another version.
 */
export function WriteOffActions({ companyId, today, docDate, lineItems, doc, me, canDraft, canAdjust, approvers, warehouse, reverseLink, summary, preview }: {
  companyId: string;
  /** The item names of the stored lines in order (line 1 first), for the date refusals that name an item. */
  /** The company's day as the server computed it (a count refusal never suggests a later day). */
  today: string;
  /** The stored date of the draft: a save with another date drops the refusal still shown here. */
  docDate?: string | null;
  lineItems: string[];
  doc: { id: string; number: string; kind: "write_off" | "reversal"; status: "draft" | "posted" | "cancelled" | "reversed"; version: number; makers: string[]; postedBy: string | null; approvedBy: string | null };
  me: Me | null; canDraft: boolean; canAdjust: boolean; approvers: ApproverOption[]; warehouse: string;
  /** Where the reversal document will be: `${prefix}<id>` carrying the current branch. */
  reverseLink: { prefix: string; branch: string | null };
  /** The lines as shown, for the approver. */
  summary: ReactNode;
  preview?: { approval?: "post" | "reverse"; stale?: boolean; replayed?: boolean; /** design previews: the answer to a post (a refusal of its date) */ failPost?: ActionResult<never> };
}) {
  const t = useTranslations("inventory.stock.writeOffs");
  const tc = useTranslations("inventory.stock.common");
  const ta = useTranslations("inventory.stock.approval");
  const ui = useUiMessages();
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const sayWarnings = useSayWarnings();
  const docErrors = useDocErrors();
  const reportDateRefusal = useReportDateRefusal();
  const postIntent = useIntentKey();
  const reverseIntent = useIntentKey();
  const [dialog, setDialog] = useState<"post" | "reverse" | "cancel" | null>(null);
  const [approval, setApproval] = useState<"post" | "reverse" | null>(preview?.approval ?? null);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError, refusal] = useRefusalError();
  /** the server's refusal behind the sentence run() returns (its fix action, nav N3) */
  const lastRefusal = useRef<ActionResult<unknown> | null>(null);
  // design previews: what an answer said
  useEffect(() => {
    if (preview?.stale) notify.warning(ta("stale"), ofThisPage(doc.id, doc.number), { op: "changed" });
    if (preview?.replayed) { notify.success(t("posted"), { doc: ofThisPage(doc.id, doc.number) }); sayWarnings({ replayed: true, warnings: null }, [], ofThisPage(doc.id, doc.number), "post"); }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  const dirty = useDraftDirty();
  useClearOnDateSaved(docDate, () => setError(null));
  const post = me ? postPath(me, doc, canAdjust) : "approval";
  const rev = me ? reversePath(me, doc, canAdjust) : "approval";

  /** Runs the post or the reversal; returns an error sentence for the dialog, or null. */
  async function run(kind: "post" | "reverse", token?: string): Promise<string | null> {
    setPending(true); setError(null); lastRefusal.current = null;
    if (kind === "post") reportDateRefusal(null);
    try {
      const res = await (kind === "post" && preview?.failPost ? Promise.resolve(preview.failPost) : kind === "post"
        ? postAdjustmentAction({ companyId, adjustmentId: doc.id, version: doc.version, requestId: postIntent.get(), approvalToken: token })
        : reverseAdjustmentAction({ companyId, adjustmentId: doc.id, reason, requestId: reverseIntent.get(), approvalToken: token })).catch(() => undefined);
      if (!res) return docErrors(undefined, true).form;
      if (!res.ok) {
        if (isStale(res)) {
          // the approver saw another version: start over from the new content (never re-send this token)
          postIntent.reset(); setApproval(null); setDialog(null); notify.warning(ta("stale"), ofThisPage(doc.id, doc.number), { op: "changed" }); refresh(); return null;
        }
        if (isConflict(res)) { (kind === "post" ? postIntent : reverseIntent).reset(); return tc("stepConflict"); }
        if (res.code === "APPROVAL_REQUIRED" && !token) { setDialog(null); setApproval(kind); return null; }
        const why = token ? approvalRefusal(res, "token") : null;
        if (why === "notAllowed" || why === "expired") return ta(`refusal.${why}`);
        // the post is judged on the draft's date: its refusals name the date, which the open editor marks too
        const e = docErrors(res, false, kind === "post" ? { dateEditable: true, lineItem: (n) => lineItems[n - 1] ?? "", today } : undefined);
        if (kind === "post") reportDateRefusal(e.fields.doc_date ?? null);
        lastRefusal.current = res;
        return e.form;
      }
      (kind === "post" ? postIntent : reverseIntent).reset();
      setDialog(null); setApproval(null);
      const d = res.data as { id?: string; number?: string };
      const number = d.number ?? "";
      if (kind === "post") notify.success(t("posted"), { key: doc.id, doc: ofThisPage(doc.id, doc.number) });
      else notify.success(t("reversed", { number }), { key: doc.id, link: d.id ? { label: t("reversedBy", { number }), href: hrefWithBranch(`${reverseLink.prefix}${d.id}`, reverseLink.branch) } : undefined });
      sayWarnings(res.data, res.warnings, ofThisPage(doc.id, doc.number), kind);
      refresh();
      return null;
    } finally {
      setPending(false);
    }
  }

  async function cancel() {
    setPending(true); setError(null);
    try {
      const res = await cancelAdjustmentAction({ companyId, adjustmentId: doc.id, reason }).catch(() => undefined);
      if (!res || !res.ok) { setError(docErrors(res, !res).form, res); return; }
      setDialog(null); notify.success(t("cancelled"), { key: doc.id, doc: ofThisPage(doc.id, doc.number) }); refresh();
    } finally {
      setPending(false);
    }
  }

  const draft = doc.status === "draft" && doc.kind === "write_off";
  const reversible = doc.status === "posted" && doc.kind === "write_off";
  return (
    <Stack>
      {draft && canDraft ? (
        <Stack>
          {post === "approval" ? <Text variant="meta">{t("approvalNeeded")}</Text> : null}
          {dirty ? <Alert tone="warning">{tc("saveFirst")}</Alert> : null}
          <Row>
            {post === "self"
              ? <Button variant="primary" pending={settling} disabled={dirty} onClick={() => { setError(null); setDialog("post"); }}>{t("post")}</Button>
              : <Button variant="primary" pending={settling} disabled={dirty} onClick={() => { setError(null); setApproval("post"); }}>{t("askApproval")}</Button>}
            <Button variant="danger" disabled={settling} onClick={() => { setError(null); setDialog("cancel"); }}>{t("cancel")}</Button>
          </Row>
        </Stack>
      ) : null}
      {reversible && canDraft ? (
        <Row><Button variant="danger" pending={settling} onClick={() => { setError(null); setDialog("reverse"); }}>{t("reverse")}</Button></Row>
      ) : null}
      <ErrorAlert error={dialog || approval ? null : error} refusal={refusal} />

      <ConfirmDialog open={dialog === "post"} title={t("postTitle")} onClose={() => setDialog(null)} onConfirm={() => void run("post").then((x) => setError(x, lastRefusal.current))}
        confirmLabel={t("post")} cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}>
        <Text>{t("postConfirm", { warehouse })}</Text>
        {summary}
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "reverse"} title={t("reverseTitle")} onClose={() => { setDialog(null); setReason(""); }}
        onConfirm={() => { if (rev === "approval") { setDialog(null); setApproval("reverse"); } else void run("reverse").then((x) => setError(x, lastRefusal.current)); }}
        confirmLabel={rev === "approval" ? t("askReverseApproval") : t("reverse")} cancelLabel={tc("back")} tone="danger" pending={pending} stall={{ message: ui.stalled }}
        notices={<ErrorAlert error={error} refusal={refusal} />} reason={{ label: t("reverseReason"), value: reason, onChange: setReason, required: true }}>
        <Text>{t("reverseConfirm", { warehouse })}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "cancel"} title={t("cancelTitle")} onClose={() => { setDialog(null); setReason(""); }} onConfirm={() => void cancel()}
        confirmLabel={t("cancel")} cancelLabel={tc("back")} tone="danger" pending={pending} notices={<ErrorAlert error={error} refusal={refusal} />}
        reason={{ label: t("cancelReason"), value: reason, onChange: setReason }}>
        <Text>{t("cancelConfirm")}</Text>
      </ConfirmDialog>
      {approval ? (
        <Suspense fallback={null}>
        <StockApproval open companyId={companyId} approvers={approvers}
          title={approval === "post" ? t("approveTitle", { number: isolated(doc.number) }) : t("approveReverseTitle", { number: isolated(doc.number) })}
          context={approval === "post" ? writeOffContext(doc.id, { post: doc.version }) : writeOffContext(doc.id, "reverse")}
          onToken={(token) => run(approval, token)} onClose={() => setApproval(null)}>
          {approval === "post" ? <Text>{t("approveIntro", { version: doc.version })}</Text> : <Text>{t("reverseConfirm", { warehouse })}</Text>}
          {approval === "reverse" && reason ? <Text variant="meta">{`${t("reverseReason")}: ${reason}`}</Text> : null}
          {summary}
        </StockApproval>
        </Suspense>
      ) : null}
    </Stack>
  );
}
