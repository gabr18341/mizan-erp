"use client";

import { recordedIn } from "@/lib/actions/recorded-read";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { Text } from "@/components/ui/text";
import { useLocale, useTranslations } from "next-intl";
import { useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { BranchScope } from "@/lib/branch/list-scope";
import type { CashAccountRow } from "@/types/accounting";
import type { BranchRow } from "@/types/platform";
import { upsertCashAccountAction } from "../actions";
import { andThen } from "@/lib/text/and-then";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Form } from "@/components/ui/Form";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

type Branch = Pick<BranchRow, "id" | "nameAr" | "nameEn" | "isActive">;

/** Cash boxes and bank accounts (cash_account_upsert creates the linked leaf account under 111 / 112). */
export function CashAccountsManager({ companyId, boxes, branches, defaultBranchId, canManage, scope = null, empty }: {
  companyId: string; boxes: CashAccountRow[]; branches: Branch[]; canManage: boolean;
  /** R42: the branch a new box starts in */
  defaultBranchId: string | null;
  /** the list is narrowed to the shell's branch (R42): a box saved in another says where it is; `empty` = its empty state */
  scope?: BranchScope | null; empty?: ReactNode;
}) {
  const t = useTranslations("accounting.cash");
  const a = useTranslations("accounting");
  const c = useTranslations("common");
  const te = useTranslations("errors");
  const tb = useTranslations("branchScope");
  const locale = useLocale();
  const ui = useUiMessages();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const once = useCreateOnce();
  const form = useActionForm(upsertCashAccountAction);
  const toggle = useActionForm(upsertCashAccountAction);
  const [editing, setEditing] = useState<CashAccountRow | "new" | null>(null);
  /** the branch of the new box `notice` tells of; judged as shown: the branch may change under it */
  const branchName = (id: string) => {
    const b = branches.find((x) => x.id === id);
    return b ? (locale === "en" && b.nameEn ? b.nameEn : b.nameAr) : "—";
  };

  /** the last one saved is in another branch than the list below shows: why it is not there (R42), as long as that is so */
  const [away, setAway] = useState<{ text: string; branch: string } | null>(null);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const d = new FormData(e.currentTarget);
    const current = editing === "new" ? null : editing;
    const input = {
      companyId,
      id: current?.id,
      kind: (current?.kind ?? String(d.get("kind"))) as "cash" | "bank",
      branchId: current ? undefined : String(d.get("branch") ?? ""),
      currency: current ? undefined : (String(d.get("currency")) as "SDG" | "USD"),
      name: String(d.get("name") ?? ""),
      nameEn: String(d.get("nameEn") ?? "").trim() || undefined,
    };
    const res = await form.submit(current ? input : once.send(input));
    if (!current && (once.refused(res) || !res)) refresh();
    if (res?.ok) {
      setEditing(null);
      setAway(input.branchId ? { text: t("saved"), branch: input.branchId } : null);
      if (replayed(res)) notify.warning(te("recorded.before"), byName(input.name), { op: "before" });
      else notify.success(t("saved"));
      refresh();
    }
  }

  async function setActive(b: CashAccountRow, isActive: boolean) {
    const res = await toggle.submit({ companyId, id: b.id, kind: b.kind, name: b.name, isActive });
    if (res?.ok) {
      notify.success(t("saved"));
      refresh();
    }
  }

  const current = editing === "new" ? null : editing;

  return (
    <div className="mz-stack mz-stack--lg">
      <ErrorAlert error={toggle.error} />
      {away && scope && away.branch !== scope.branchId ? <Alert tone="info"><span data-testid="saved-elsewhere">{andThen(away.text, tb("elsewhere", { branch: branchName(away.branch) }))}</span></Alert> : null}
      {canManage ? (
        <div className="mz-row">
          <Button variant="primary" onClick={() => { setEditing("new"); }}>{t("add")}</Button>
        </div>
      ) : null}
      <Card>
        {boxes.length === 0 ? (
          <>{/* D9 (nav N3): who adds them, for a member who reads only */}{empty ?? <p className="mz-body">{t("empty")}</p>}{canManage ? null : <Text variant="meta">{t("whoAdds")}</Text>}</>
        ) : (
          <div className="mz-table-wrap">
            <table className="mz-table">
              <thead>
                <tr>
                  <th scope="col">{t("code")}</th>
                  <th scope="col" className="mz-col-name">{t("name")}</th>
                  <th scope="col">{t("kind")}</th>
                  <th scope="col" className="mz-hide-sm">{t("branch")}</th>
                  <th scope="col">{t("currency")}</th>
                  <th scope="col">{a("vouchers.status")}</th>
                  {canManage ? <th scope="col"><span className="mz-sr">{c("edit")}</span></th> : null}
                </tr>
              </thead>
              <tbody>
                {boxes.map((b) => (
                  <tr key={b.id} className={b.isActive ? undefined : "is-inactive"}>
                    <td><span className="mz-code">{b.code ?? "—"}</span></td>
                    <td>{b.name}</td>
                    <td>{t(`kinds.${b.kind}`)}</td>
                    <td className="mz-hide-sm">{branchName(b.branchId)}</td>
                    <td><span className="mz-code">{b.currency}</span></td>
                    <td>
                      <StatusBadge tone={b.isActive ? "posted" : "neutral"}>
                        {a(`status.${b.isActive ? "active" : "inactive"}`)}
                      </StatusBadge>
                    </td>
                    {canManage ? (
                      <td>
                        <div className="mz-actions">
                          <Button variant="ghost" onClick={() => { setEditing(b); }}>
                            {c("edit")}<span className="mz-sr"> {b.name}</span>
                          </Button>
                          <Button variant="ghost" disabled={toggle.pending || settling} onClick={() => setActive(b, !b.isActive)}>
                            {b.isActive ? t("deactivate") : t("activate")}<span className="mz-sr"> {b.name}</span>
                          </Button>
                        </div>
                      </td>
                    ) : null}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      {canManage ? (
        <Dialog open={editing !== null} onClose={() => setEditing(null)} title={current ? current.name : t("add")} closeLabel={c("cancel")}>
          <Form key={current?.id ?? "new"} onSubmit={onSubmit} native>
            {current ? null : <RecordedBefore answer={once.earlierOf()} about={branches.find((b) => b.id === recordedIn(once.earlierOf() ?? undefined)?.of)?.nameAr} />}
            <ErrorAlert error={form.error && (current || !once.earlierOf()) ? form.error : null} />
            {!current ? (
              <div className="mz-grid-2">
                <Field as="select" label={t("kind")} name="kind" defaultValue="cash" error={form.fields.kind}>
                  <option value="cash">{t("kinds.cash")}</option>
                  <option value="bank">{t("kinds.bank")}</option>
                </Field>
                <Field as="select" label={t("currency")} name="currency" defaultValue="SDG" error={form.fields.currency}>
                  <option value="SDG">SDG</option>
                  <option value="USD">USD</option>
                </Field>
                <SearchSelect label={t("branch")} name="branch" required error={form.fields.branchId} messages={ui.select}
                  defaultValue={defaultBranchId ?? undefined}
                  options={branches.filter((b) => b.isActive).map((b) => ({ value: b.id, label: locale === "en" && b.nameEn ? b.nameEn : b.nameAr }))} />
              </div>
            ) : null}
            <Field label={t("name")} name="name" required maxLength={120} defaultValue={current?.name} error={form.fields.name} />
            <Field label={`${t("nameEn")} (${c("optional")})`} name="nameEn" maxLength={120} dir="ltr" error={form.fields.nameEn} />
            <div className="mz-row">
              <Button variant="primary" type="submit" disabled={form.pending}>{c("save")}</Button>
            </div>
          </Form>
        </Dialog>
      ) : null}
    </div>
  );
}
