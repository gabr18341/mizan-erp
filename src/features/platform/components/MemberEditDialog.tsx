"use client";

import { useLocale, useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { FormDialog } from "@/components/ui/dialogs";
import { Checkbox, Fieldset, Select } from "@/components/ui/inputs";
import { Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { BranchRow, MemberRow } from "@/types/platform";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { updateMemberAction } from "../actions";
import { INVITE_ROLES, editableRoles, mayHoldAllBranches, memberPatch, memberUpdateErrorKey } from "./member-edit-model";

/**
 * «عدّل» a member's role and branches (member_update; nav round N2). The RPC decides everything (members.manage, the last owner is
 * never demoted, only an owner grants or removes «owner», a branch list unless the role may work in all branches); each refusal is
 * shown as its own sentence. The form is keyed by the member, so it opens with his current values.
 */
export function MemberEditDialog(props: {
  companyId: string; member: MemberRow | null; who: string; callerIsOwner: boolean;
  /** the signed-in member: an owner who removes his own owner role is asked once more (round 1, minor 4) */
  self: boolean;
  branches: Pick<BranchRow, "id" | "nameAr" | "nameEn">[];
  onClose: () => void; onSaved: () => void;
}) {
  return props.member ? <EditForm key={props.member.id} {...props} member={props.member} /> : null;
}

function EditForm({ companyId, member, who, callerIsOwner, self, branches, onClose, onSaved }: {
  companyId: string; member: MemberRow; who: string; callerIsOwner: boolean; self: boolean;
  branches: Pick<BranchRow, "id" | "nameAr" | "nameEn">[];
  onClose: () => void; onSaved: () => void;
}) {
  const t = useTranslations("settings.members.edit");
  const tm = useTranslations("settings.members");
  const r = useTranslations("roles");
  const c = useTranslations("common");
  const locale = useLocale();
  const [role, setRole] = useState(member.role);
  const [all, setAll] = useState(member.allBranches);
  const [ids, setIds] = useState<string[]>(member.branchIds);
  const [error, setError] = useErrorState<string | null>(null);
  const [pending, setPending] = useState(false);
  const [confirming, setConfirming] = useState(false);
  // giving up one's own owner role cannot be undone by oneself: the first press warns, the second saves
  const selfDemotion = self && member.role === "owner" && role !== "owner";
  const roles = editableRoles(INVITE_ROLES, callerIsOwner, member.role);
  const allowed = mayHoldAllBranches(role);

  async function save(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const patch = memberPatch(member, { role, allBranches: all, branchIds: ids });
    if ("problem" in patch) return setError(t(`errors.${patch.problem}`));
    if (selfDemotion && !confirming) return setConfirming(true);
    setPending(true); setError(null);
    try {
      const res = await updateMemberAction({ companyId, memberId: member.id, ...patch });
      if (res.ok) return onSaved();
      setError(t(`errors.${memberUpdateErrorKey(res) ?? "other"}`));
    } catch (err) {
      setError(isStaleActionError(err) ? t("errors.stale") : t("errors.network"));
    } finally {
      setPending(false);
    }
  }

  return (
    <FormDialog open title={t("title", { who })} onClose={onClose} onSubmit={save} pending={pending} error={error}
      submitLabel={selfDemotion && confirming ? t("selfDemoteConfirm") : c("save")} cancelLabel={c("cancel")}>
      {selfDemotion && confirming ? <Alert tone="warning">{t("selfDemoteWarning")}</Alert> : null}
      <Select label={t("role")} value={role} onChange={(e) => { setRole(e.target.value); setConfirming(false); }}
        options={roles.map((x) => ({ value: x, label: r.has(x) ? r(x) : x }))} />
      {member.role === "owner" && !callerIsOwner ? <Text variant="meta">{t("ownerOnlyHint")}</Text> : null}
      {allowed ? <Checkbox label={tm("allBranches")} checked={all} onChange={(e) => setAll(e.target.checked)} /> : null}
      {!allowed || !all ? (
        <Fieldset>
          <Text variant="meta">{tm("branchesLabel")}</Text>
          {branches.map((b) => (
            <Checkbox key={b.id} label={locale === "en" && b.nameEn ? b.nameEn : b.nameAr} checked={ids.includes(b.id)}
              onChange={(e) => setIds((cur) => (e.target.checked ? [...cur, b.id] : cur.filter((x) => x !== b.id)))} />
          ))}
          <Text variant="meta">{t("branchesHint")}</Text>
        </Fieldset>
      ) : null}
      {member.status === "suspended" ? <Alert tone="info">{t("suspendedHint")}</Alert> : null}
    </FormDialog>
  );
}
