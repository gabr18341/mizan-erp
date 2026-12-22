"use client";

import { recordedIn } from "@/lib/actions/recorded";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { BranchRow, MemberRow } from "@/types/platform";
import { cancelInviteAction, clearPinAction, clearPosPinAction, inviteMemberAction, reactivateMemberAction, reissueInviteAction, suspendMemberAction } from "../actions";
import { MemberEditDialog } from "./MemberEditDialog";
import { INVITE_ROLES, memberActError } from "./member-edit-model";

// Owner is never invitable; the RPC rejects it too. Names come from messages (roles.*). Shared with the edit dialog.

export function MembersManager({
  companyId,
  companyName,
  currentUserId,
  members,
  branches,
  callerIsOwner = false,
  invites = {},
}: {
  companyId: string;
  companyName: string;
  currentUserId: string;
  members: MemberRow[];
  branches: Pick<BranchRow, "id" | "nameAr" | "nameEn">[];
  /** only an owner grants or removes the owner role (member_update says so too) */
  callerIsOwner?: boolean;
  /** member_invites: each open invite's expiry (nav round N4 item 7) */
  invites?: Record<string, { expiresAt: string | null; expired: boolean }>;
}) {
  const t = useTranslations("settings.members");
  const r = useTranslations("roles");
  const s = useTranslations("status.member");
  const f = useTranslations("fields");
  const c = useTranslations("common");
  const locale = useLocale();
  const router = useRouter();
  const once = useCreateOnce();
  const named = recordedIn(once.earlierOf() ?? undefined);
  const invite = useActionForm(inviteMemberAction);
  const suspend = useActionForm(suspendMemberAction);
  const [link, setLink] = useState<{ email: string; url: string } | null>(null);
  const [confirming, setConfirming] = useState<string | null>(null);
  // a member forgot their POS PIN: the screen is members.manage only (the page checks it, member_clear_pos_pin checks it again)
  const clearPin = useActionForm(clearPosPinAction);
  const [clearing, setClearing] = useState<string | null>(null);
  const [cleared, setCleared] = useState<string | null>(null);
  // nav round N4 item 7: the approval PIN cleared by the owner / manager, invites re-issued or cancelled, a suspended member back
  const act = useActionForm(reissueInviteAction);
  const cancelInv = useActionForm(cancelInviteAction);
  const reactivate = useActionForm(reactivateMemberAction);
  const clearAppPin = useActionForm(clearPinAction);
  const [asking, setAsking] = useState<{ id: string; kind: "cancel" | "clearPin" | "reissue" } | null>(null);
  const [actMsg, setActMsg] = useState<{ text: string; ok: boolean } | null>(null);
  const actText = (res: Parameters<typeof memberActError>[0], fallback: string | null) => {
    const k = memberActError(res);
    return k ? t(`act.errors.${k}`) : fallback ?? t("act.errors.other");
  };
  async function memberAct(kind: "reissue" | "cancel" | "reactivate" | "clearPin", m: MemberRow) {
    setActMsg(null);
    setAsking(null);
    const form = kind === "reissue" ? act : kind === "cancel" ? cancelInv : kind === "reactivate" ? reactivate : clearAppPin;
    const res = await form.submit({ companyId, memberId: m.id });
    if (!res?.ok) return setActMsg({ text: res ? actText(res, form.error) : t("act.errors.other"), ok: false });
    if (kind === "reissue") {
      const token = (res.data as { invite_token?: string }).invite_token;
      if (token) setLink({ email: m.email ?? "", url: `${window.location.origin}/invite/${token}` });
      setActMsg({ text: t("act.reissued"), ok: true });
    } else if (kind === "clearPin") {
      setActMsg({ text: (res.data as { had_pin?: boolean }).had_pin ? t("act.pinCleared") : t("act.pinNone"), ok: true });
    } else setActMsg({ text: t(kind === "cancel" ? "act.cancelled" : "act.reactivated"), ok: true });
    router.refresh();
  }
  const day = (iso: string) => new Intl.DateTimeFormat(locale === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "medium" }).format(new Date(iso));

  // the member whose role and branches are being edited (member_update; nav round N2)
  const [editing, setEditing] = useState<MemberRow | null>(null);
  const [edited, setEdited] = useState(false);

  const branchName = (id: string) => {
    const b = branches.find((x) => x.id === id);
    return b ? (locale === "en" && b.nameEn ? b.nameEn : b.nameAr) : "";
  };

  async function onInvite(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = e.currentTarget;
    const data = new FormData(form);
    const email = String(data.get("email"));
    setLink(null);
    const res = await invite.submit(once.send(email.toLowerCase(), {
      companyId,
      email,
      role: String(data.get("role")),
      branchIds: data.getAll("branchIds").map(String),
    }, { list: members }));
    if (once.refused(res) || !res) router.refresh();
    if (res?.ok) {
      const token = (res.data as { invite_token: string }).invite_token;
      setLink({ email, url: `${window.location.origin}/invite/${token}` });
      form.reset();
      router.refresh();
    }
  }

  const tone = (st: MemberRow["status"]) => (st === "active" ? "posted" : st === "invited" ? "draft" : "cancelled");

  return (
    <div className="mz-stack mz-stack--lg">
      <Card>
        {suspend.error ? <Banner tone="error">{suspend.error}</Banner> : null}
        {clearPin.error ? <Banner tone="error">{clearPin.error}</Banner> : null}
        {cleared ? <Banner tone="success">{cleared}</Banner> : null}
        {edited ? <Banner tone="success">{t("edit.saved")}</Banner> : null}
        {actMsg ? <Banner tone={actMsg.ok ? "success" : "error"}>{actMsg.text}</Banner> : null}
        {members.length === 0 ? (
          <p className="mz-body">{t("empty")}</p>
        ) : (
          <div className="mz-table-wrap">
            <table className="mz-table">
              <thead>
                <tr>
                  <th scope="col">{t("columns.user")}</th>
                  <th scope="col">{t("columns.role")}</th>
                  <th scope="col">{t("columns.branches")}</th>
                  <th scope="col">{t("columns.status")}</th>
                  <th scope="col">
                    <span className="mz-sr">{t("edit.action")}</span>
                  </th>
                  <th scope="col">
                    <span className="mz-sr">{t("clearPosPin")}</span>
                  </th>
                  <th scope="col">
                    <span className="mz-sr">{t("suspend")}</span>
                  </th>
                </tr>
              </thead>
              <tbody>
                {members.map((m) => (
                  <tr key={m.id}>
                    <td>
                      {m.userId === currentUserId ? (
                        t("you")
                      ) : m.email ? (
                        <bdi dir="ltr">{m.email}</bdi>
                      ) : (
                        t("unknownUser")
                      )}
                    </td>
                    <td>{r.has(m.role) ? r(m.role) : m.role}</td>
                    <td>{m.allBranches ? t("allBranches") : new Intl.ListFormat(locale, { style: "narrow", type: "unit" }).format(m.branchIds.map(branchName))}</td>
                    <td>
                      <StatusBadge tone={tone(m.status)}>{s(m.status)}</StatusBadge>
                      {/* the link of an invite is shown once and only its hash is kept: it cannot be shown again (B5, see the report) */}
                      {m.status === "invited" ? (
                        <span className="mz-meta"> {invites[m.id]?.expired ? t("act.expired")
                          : invites[m.id]?.expiresAt ? t("act.expires", { date: day(invites[m.id]?.expiresAt as string) }) : t("invitedHint")}</span>
                      ) : null}
                      {m.status === "invited" ? (
                        <div className="mz-row">
                          {asking?.id === m.id && asking.kind === "reissue" ? (
                            <>
                              <span className="mz-meta">{t("act.reissueConfirm")}</span>
                              <Button variant="primary" disabled={act.pending} onClick={() => void memberAct("reissue", m)}>{c("confirm")}</Button>
                              <Button onClick={() => setAsking(null)}>{c("cancel")}</Button>
                            </>
                          ) : <Button variant="ghost" onClick={() => setAsking({ id: m.id, kind: "reissue" })}>{t("act.reissue")}</Button>}
                          {asking?.id === m.id && asking.kind === "cancel" ? (
                            <>
                              <span className="mz-meta">{t("act.cancelConfirm")}</span>
                              <Button variant="danger" disabled={cancelInv.pending} onClick={() => void memberAct("cancel", m)}>{c("confirm")}</Button>
                              <Button onClick={() => setAsking(null)}>{c("cancel")}</Button>
                            </>
                          ) : <Button variant="ghost" onClick={() => setAsking({ id: m.id, kind: "cancel" })}>{t("act.cancel")}</Button>}
                        </div>
                      ) : null}
                      {m.status === "suspended" ? (
                        <div className="mz-row">
                          <Button variant="ghost" disabled={reactivate.pending} onClick={() => void memberAct("reactivate", m)}>{t("act.reactivate")}</Button>
                        </div>
                      ) : null}
                      {/* the approval PIN of ANOTHER active member (member_clear_pin); one's own is changed with the current PIN (N6: member_id/self) */}
                      {m.status === "active" && m.userId !== currentUserId ? (
                        asking?.id === m.id && asking.kind === "clearPin" ? (
                          <div className="mz-row">
                            <span className="mz-meta">{t("act.clearPinConfirm")}</span>
                            <Button variant="danger" disabled={clearAppPin.pending} onClick={() => void memberAct("clearPin", m)}>{c("confirm")}</Button>
                            <Button onClick={() => setAsking(null)}>{c("cancel")}</Button>
                          </div>
                        ) : <div className="mz-row"><Button variant="ghost" onClick={() => setAsking({ id: m.id, kind: "clearPin" })}>{t("act.clearPin")}</Button></div>
                      ) : null}
                    </td>
                    <td>
                      <Button onClick={() => { setEdited(false); setEditing(m); }}>{t("edit.action")}</Button>
                    </td>
                    <td>
                      {m.status === "active" && m.userId !== currentUserId ? (
                        clearing === m.id ? (
                          <div className="mz-row">
                            <span className="mz-meta">{t("clearPosPinConfirm")}</span>
                            <Button
                              variant="danger"
                              disabled={clearPin.pending}
                              onClick={async () => {
                                const res = await clearPin.submit({ companyId, memberId: m.id });
                                setClearing(null);
                                if (res?.ok) setCleared((res.data as { had_pos_pin?: boolean }).had_pos_pin ? t("clearPosPinDone") : t("clearPosPinNone"));
                              }}
                            >
                              {c("confirm")}
                            </Button>
                            <Button onClick={() => setClearing(null)}>{c("cancel")}</Button>
                          </div>
                        ) : (
                          <Button onClick={() => { setCleared(null); setClearing(m.id); }}>{t("clearPosPin")}</Button>
                        )
                      ) : null}
                    </td>
                    <td>
                      {m.status !== "suspended" && m.role !== "owner" && m.userId !== currentUserId ? (
                        confirming === m.id ? (
                          <div className="mz-row">
                            <span className="mz-meta">{t("suspendConfirm")}</span>
                            <Button
                              variant="danger"
                              disabled={suspend.pending}
                              onClick={async () => {
                                const res = await suspend.submit({ companyId, memberId: m.id });
                                setConfirming(null);
                                if (res?.ok) router.refresh();
                              }}
                            >
                              {c("confirm")}
                            </Button>
                            <Button onClick={() => setConfirming(null)}>{c("cancel")}</Button>
                          </div>
                        ) : (
                          <Button variant="danger" onClick={() => setConfirming(m.id)}>
                            {t("suspend")}
                          </Button>
                        )
                      ) : null}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      <Card>
        <form onSubmit={onInvite} className="mz-stack">
          <h2 className="mz-h-feature">{t("inviteTitle")}</h2>
          <RecordedBefore answer={once.earlierOf()} about={named?.of ? r(named.of) : undefined} />
          {invite.error && !once.earlierOf() ? <Banner tone="error">{invite.error}</Banner> : null}
          <div className="mz-grid-2">
            <Field label={f("email")} name="email" type="email" dir="ltr" required error={invite.fields.email} />
            <Field label={f("role")} as="select" name="role" defaultValue="cashier" error={invite.fields.role}>
              {INVITE_ROLES.map((role) => (
                <option key={role} value={role}>
                  {r(role)}
                </option>
              ))}
            </Field>
          </div>
          <fieldset className="mz-stack" style={{ border: 0, padding: 0, margin: 0 }}>
            <legend className="mz-field__label">{t("branchesLabel")}</legend>
            {branches.map((b) => (
              <label key={b.id} className="mz-check">
                <input type="checkbox" name="branchIds" value={b.id} />
                <span>{locale === "en" && b.nameEn ? b.nameEn : b.nameAr}</span>
              </label>
            ))}
            <span className={invite.fields.branchIds ? "mz-field__hint mz-field--error" : "mz-field__hint"}>
              {invite.fields.branchIds ?? t("branchesHint")}
            </span>
          </fieldset>
          <div>
            <Button variant="primary" type="submit" disabled={invite.pending}>
              {t("send")}
            </Button>
          </div>
        </form>
      </Card>

      <MemberEditDialog companyId={companyId} member={editing} branches={branches} callerIsOwner={callerIsOwner}
        self={!!editing && editing.userId === currentUserId}
        who={editing ? (editing.userId === currentUserId ? t("you") : editing.email ?? t("unknownUser")) : ""}
        onClose={() => setEditing(null)} onSaved={() => { setEditing(null); setEdited(true); router.refresh(); }} />

      {link ? (
        <Card tone="ice">
          <div className="mz-stack">
            <h2 className="mz-h-feature">{t("inviteReady", { email: link.email })}</h2>
            <Field label={t("linkLabel")} readOnly dir="ltr" value={link.url} onFocus={(e) => e.currentTarget.select()} />
            <div>
              <a
                className="mz-btn"
                href={`https://wa.me/?text=${encodeURIComponent(t("whatsappText", { company: companyName, link: link.url }))}`}
                target="_blank"
                rel="noreferrer"
              >
                {t("whatsapp")}
              </a>
            </div>
          </div>
        </Card>
      ) : null}
    </div>
  );
}
