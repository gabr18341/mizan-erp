"use client";

import { recordedIn } from "@/lib/actions/recorded-read";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useLostName } from "@/lib/hooks/useLostName";
import { useLocale, useTranslations } from "next-intl";
import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { ProgressList } from "@/components/ui/ProgressList";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { inviteUrl } from "@/lib/actions/invite-link";
import type { BranchRow, InviteProgress, MemberEntry, MemberRow } from "@/types/platform";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { ErrorAlert } from "@/components/ui/Alert";
import { Form } from "@/components/ui/Form";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { cancelInviteAction, clearPinAction, clearPosPinAction, inviteMemberAction, reactivateMemberAction, reissueInviteAction, suspendMemberAction } from "../actions";
import { InviteLinkCard, InvitesList, useMoment } from "./InvitesList";
import type { IssuedLink } from "./InvitesList";
import { memberEntry } from "./invite-progress";
import { MemberEditDialog } from "./MemberEditDialog";
import { INVITE_ROLES, memberActError } from "./member-edit-model";

// Without a connection a press here is refused at once and in words. Kept waiting, it would go out by itself later: an e-mail, a new link, somebody suspended.
const ONLINE = { failOffline: true };

// Owner is never invitable; the RPC rejects it too. Names come from messages (roles.*). Shared with the edit dialog.

export function MembersManager({
  companyId,
  companyName,
  currentUserId,
  members,
  branches,
  callerIsOwner = false,
  progress = { invites: {}, members: {} },
}: {
  companyId: string;
  companyName: string;
  currentUserId: string;
  members: MemberRow[];
  branches: Pick<BranchRow, "id" | "nameAr" | "nameEn">[];
  /** only an owner grants or removes the owner role (member_update says so too) */
  callerIsOwner?: boolean;
  /** member_invites (T010): how far each invited person got, and when each member accepted and last signed in */
  progress?: { invites: Record<string, InviteProgress>; members: Record<string, MemberEntry> };
}) {
  const t = useTranslations("settings.members");
  const r = useTranslations("roles");
  const s = useTranslations("status.member");
  const f = useTranslations("fields");
  const c = useTranslations("common");
  const te = useTranslations("errors");
  const { message } = useErrorMessages();
  const locale = useLocale();
  const { refresh, settling } = useSettledRefresh();
  const once = useLostName();
  const named = recordedIn(once.earlier ?? undefined);
  const formEmail = useRef<HTMLInputElement>(null);
  /** The address of the last «send»: a refusal says what it is here already. */
  const [asked, setAsked] = useState("");
  /** The refusal of the form is the last answer; a press on a row takes its place. */
  const [formSaid, setFormSaid] = useState(false);
  const [sendingId, setSendingId] = useState<string | null>(null);
  const invite = useActionForm(inviteMemberAction, ONLINE);
  const suspend = useActionForm(suspendMemberAction, ONLINE);
  // the link just issued, shown once where it was asked for: under the form (no memberId) or on the invitation's own row
  const [link, setLink] = useState<(IssuedLink & { memberId?: string }) | null>(null);
  // a member forgot their POS PIN: the screen is members.manage only (the page checks it, member_clear_pos_pin checks it again)
  const clearPin = useActionForm(clearPosPinAction, ONLINE);
  // nav round N4 item 7: the approval PIN cleared by the owner / manager, invites re-issued or cancelled, a suspended member back
  const act = useActionForm(reissueInviteAction, ONLINE);
  const cancelInv = useActionForm(cancelInviteAction, ONLINE);
  const reactivate = useActionForm(reactivateMemberAction, ONLINE);
  const clearAppPin = useActionForm(clearPinAction, ONLINE);
  const [asking, setAsking] = useState<{ id: string; kind: "clearPin" | "clearPosPin" | "suspend" } | null>(null);
  const notify = useNotify();
  /** a later press on a person was answered: what the card of an issued link said of its e-mail is over */
  const [answered, setAnswered] = useState(false);
  const actText = (res: Parameters<typeof memberActError>[0], fallback: string | null) => {
    const k = memberActError(res);
    return k ? t(`act.errors.${k}`) : fallback ?? t("act.errors.other");
  };
  async function memberAct(kind: "reissue" | "cancel" | "reactivate" | "clearPin", m: MemberRow) {
    setAnswered(false);
    notify.dismiss("member");
    setFormSaid(false);
    setAsking(null);
    const say = (text: string, ok: boolean) => { setAnswered(true); notify[ok ? "success" : "error"](text, { key: "member" }); };
    const form = kind === "reissue" ? act : kind === "cancel" ? cancelInv : kind === "reactivate" ? reactivate : clearAppPin;
    if (kind === "reissue") setSendingId(m.id);
    const res = await form.submit({ companyId, memberId: m.id });
    setSendingId(null);
    if (!res?.ok) return say(res ? actText(res, message(res)) : te("network"), false); // of this answer: form.error is still the one before
    // the link on the screen was this invitation's: it is dead now. Another one's stays: it cannot be shown again
    if (kind === "cancel" && link?.email.toLowerCase() === m.email?.toLowerCase()) setLink(null);
    if (kind === "reissue") {
      const d = res.data as { invite_token?: string; email_sent?: boolean; email_capped?: boolean };
      if (d.invite_token) setLink({ email: m.email ?? "", url: inviteUrl(window.location.origin, d.invite_token), mailed: d.email_sent === true, capped: d.email_capped === true, memberId: m.id });
    } else if (kind === "clearPin") {
      say((res.data as { had_pin?: boolean }).had_pin ? t("act.pinCleared") : t("act.pinNone"), true);
    } else say(t(kind === "cancel" ? "act.cancelled" : "act.reactivated"), true);
    refresh();
  }
  const moment = useMoment();
  async function clearPos(m: MemberRow) {
    const res = await clearPin.submit({ companyId, memberId: m.id });
    setAsking(null);
    if (res?.ok) notify.success((res.data as { had_pos_pin?: boolean }).had_pos_pin ? t("clearPosPinDone") : t("clearPosPinNone"));
  }
  async function stop(m: MemberRow) {
    const res = await suspend.submit({ companyId, memberId: m.id });
    setAsking(null);
    if (res?.ok) { notify.success(t("suspended"), { key: "member", doc: byName(m.email ?? "") }); refresh(); }
  }

  // the member whose role and branches are being edited (member_update; nav round N2)
  const [editing, setEditing] = useState<MemberRow | null>(null);

  const branchName = (id: string) => {
    const b = branches.find((x) => x.id === id);
    return b ? (locale === "en" && b.nameEn ? b.nameEn : b.nameAr) : "";
  };
  const branchesOf = (m: MemberRow) => (m.allBranches ? t("allBranches") : new Intl.ListFormat(locale, { style: "narrow", type: "unit" }).format(m.branchIds.map(branchName)));
  // an invitation becomes a user when it is accepted (T010): until then it stands in its own list
  const invites = members.filter((m) => m.status === "invited");
  const users = members.filter((m) => m.status !== "invited");

  async function onInvite(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = e.currentTarget;
    const data = new FormData(form);
    const email = String(data.get("email"));
    setAnswered(false);
    notify.dismiss("member");
    setFormSaid(true);
    setAsked(email.trim().toLowerCase());
    const res = await invite.submit(once.send(email.toLowerCase(), {
      companyId,
      email,
      role: String(data.get("role")),
      branchIds: data.getAll("branchIds").map(String),
    }));
    // unheard: the list is read again, it may have been made. Not without a connection: the refresh itself would fail and leave the browser's own «no internet» page
    if (once.refused(res) || (!res && navigator.onLine)) refresh();
    if (res?.ok) {
      const d = res.data as { invite_token: string; email_sent?: boolean; email_capped?: boolean };
      setLink({ email, url: inviteUrl(window.location.origin, d.invite_token), mailed: d.email_sent === true, capped: d.email_capped === true });
      form.reset();
      refresh();
    }
  }

  // the address is here already: say how, and what to press
  const known = invite.refusal?.code === "DUPLICATE" ? members.find((m) => m.email?.toLowerCase() === asked) : undefined;
  const refusal = formSaid && !once.earlier && !invite.pending ? invite.error : null;
  const already = known ? t(known.status === "invited" ? "alreadyInvited" : "alreadyMember") : undefined;
  // said once, in the field it is about, which takes the focus
  useEffect(() => { if (refusal && already) formEmail.current?.focus(); }, [refusal, already]);
  const tone = (st: MemberRow["status"]) => (st === "active" ? "posted" : "cancelled");

  return (
    <div className="mz-stack mz-stack--lg">
      <div><Button icon="users" onClick={() => { formEmail.current?.scrollIntoView({ block: "center" }); formEmail.current?.focus({ preventScroll: true }); }}>{t("inviteJump")}</Button></div>
      <InvitesList sendingId={sendingId}
        answer={(id) => (link?.memberId === id ? <InviteLinkCard key={link.url} link={link} companyName={companyName} again quiet={answered || !!refusal} /> : null)}
        invites={invites} progress={progress.invites} branchesOf={branchesOf} pending={act.pending || cancelInv.pending || settling}
        onResend={(m) => void memberAct("reissue", m)} onCancel={(m) => void memberAct("cancel", m)} onEdit={(m) => { setEditing(m); }} />
      <Card>
        <ErrorAlert error={suspend.error} />
        <ErrorAlert error={clearPin.error} />
        <div className="mz-stack">
        <h2 className="mz-h-feature">{t("usersTitle")}</h2>
        <ProgressList label={t("usersTitle")} rows={users.map((m) => {
          const ask = asking?.id === m.id ? asking.kind : null;
          const other = m.userId !== currentUserId;
          const name = progress.members[m.id]?.name;
          return {
            id: m.id, asking: ask !== null,
            name: !other ? t("you") : name ? <bdi>{name}</bdi> : m.email ? <bdi dir="ltr">{m.email}</bdi> : t("unknownUser"),
            about: <>{other && name && m.email ? <><bdi dir="ltr">{m.email}</bdi><br /></> : null}{`${r.has(m.role) ? r(m.role) : m.role}${c("listComma")}${branchesOf(m)}`}</>,
            state: <StatusBadge tone={tone(m.status)}>{s(m.status)}</StatusBadge>,
            note: <Entry entry={progress.members[m.id]} moment={moment} />,
            actions: ask ? (
              <>
                <span className="mz-meta">{t(ask === "clearPin" ? "act.clearPinConfirm" : ask === "clearPosPin" ? "clearPosPinConfirm" : "suspendConfirm")}</span>
                <Button variant="danger" disabled={clearAppPin.pending || clearPin.pending || suspend.pending}
                  onClick={() => void (ask === "clearPin" ? memberAct("clearPin", m) : ask === "clearPosPin" ? clearPos(m) : stop(m))}>{c("confirm")}</Button>
                <Button onClick={() => setAsking(null)}>{c("cancel")}</Button>
              </>
            ) : (
              <>
                <Button onClick={() => { setEditing(m); }}>{t("edit.action")}</Button>
                {m.status === "suspended" ? <Button variant="ghost" disabled={reactivate.pending || settling} onClick={() => void memberAct("reactivate", m)}>{t("act.reactivate")}</Button> : null}
                {/* the PINs of ANOTHER active member (member_clear_pin, member_clear_pos_pin); one's own is changed with the current PIN (N6: member_id/self) */}
                {m.status === "active" && other ? (
                  <>
                    <Button variant="ghost" onClick={() => { setAsking({ id: m.id, kind: "clearPosPin" }); }}>{t("clearPosPin")}</Button>
                    <Button variant="ghost" onClick={() => setAsking({ id: m.id, kind: "clearPin" })}>{t("act.clearPin")}</Button>
                  </>
                ) : null}
                {m.status === "active" && m.role !== "owner" && other ? <Button variant="danger" disabled={settling} onClick={() => setAsking({ id: m.id, kind: "suspend" })}>{t("suspend")}</Button> : null}
              </>
            ),
          };
        })} />
        </div>
      </Card>

      <Card>
        <div className="mz-stack mz-stack--lg">
        <Form onSubmit={onInvite} native>
          <h2 className="mz-h-feature">{t("inviteTitle")}</h2>
          <RecordedBefore answer={once.earlier} about={named?.of ? r(named.of) : undefined} />
          <div className="mz-grid-2">
            <Field ref={formEmail} label={f("email")} name="email" type="email" dir="ltr" required error={formSaid ? already ?? invite.fields.email : undefined} />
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
            <Button variant="primary" type="submit" pending={invite.pending} pendingLabel={t("sending")}>
              {t("send")}
            </Button>
          </div>
          <ErrorAlert error={already ? null : refusal} />
          <p className="mz-meta">{t("sendHint")}</p>
        </Form>
        {link && !link.memberId ? <InviteLinkCard key={link.url} link={link} companyName={companyName} quiet={answered || !!refusal} /> : null}
        </div>
      </Card>

      <MemberEditDialog companyId={companyId} member={editing} branches={branches} callerIsOwner={callerIsOwner}
        self={!!editing && editing.userId === currentUserId}
        who={editing ? (editing.userId === currentUserId ? t("you") : editing.email ?? t("unknownUser")) : ""}
        onClose={() => setEditing(null)} onSaved={() => { setEditing(null); notify.success(t("edit.saved")); refresh(); }} />
    </div>
  );
}

/** When he accepted his invitation and last signed in, or that he has not come in yet (T010). */
function Entry({ entry, moment }: { entry: MemberEntry | undefined; moment: (iso: string) => string }) {
  const t = useTranslations("settings.members");
  const e = memberEntry(entry);
  const last = e.notEntered ? t("notEntered") : e.lastSignInAt ? t("lastSeen", { date: moment(e.lastSignInAt) }) : null;
  return (
    <>
      {e.acceptedAt ? <>{t("joinedOn", { date: moment(e.acceptedAt) })}<br /></> : null}
      {last}
    </>
  );
}
