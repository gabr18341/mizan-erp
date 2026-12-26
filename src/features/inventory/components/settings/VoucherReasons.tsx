"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import type { CreateOnce } from "@/lib/hooks/useCreateOnce";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useReducer, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FormDialog } from "@/components/ui/dialogs";
import { CodeInput, TextInput } from "@/components/ui/inputs";
import { Stack } from "@/components/ui/layout";
import { Restricted } from "@/components/ui/Restricted";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Tag } from "@/components/ui/Tag";
import { Heading, SrOnly, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { NO_REFUSAL, rowRefusalReducer } from "@/lib/hooks/row-refusal";
import type { ActionResult } from "@/lib/actions/result";
import type { VoucherDirection, VoucherReason } from "@/types/voucher";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { saveVoucherReasonAction } from "../../actions";
import { reasonChanges } from "./settings-model";
import type { ReasonAccountOption } from "./settings-model";

type Editing = { kind: "new"; direction: VoucherDirection } | { kind: "edit"; row: VoucherReason };
/** Design preview only: open the dialog at once with a refusal, or show a row refusal. */
export type ReasonsPreview = { editing?: string; adding?: VoucherDirection; dialogError?: ActionResult<never>; rowError?: ActionResult<never> };

/**
 * The reasons of the manual stock vouchers (inventory settings): per direction, each with the account it posts to. Everyone who reads
 * vouchers sees them; only a member the database lets manage them (accounting.settings.manage: owner, accountant) gets the controls.
 * The account list is a helpful filter; the database's refusal of an account is always shown, field by field.
 */
export function VoucherReasons({ companyId, reasons, accounts, canManage, preview }: {
  companyId: string; reasons: VoucherReason[] | null; accounts: ReasonAccountOption[]; canManage: boolean; preview?: ReasonsPreview;
}) {
  const t = useTranslations("settings.inventory.reasons");
  const locale = useLocale();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const { message, network } = useErrorMessages();
  const once = useCreateOnce();
  const rowForm = useActionForm(saveVoucherReasonAction);
  const [row, dispatch] = useReducer(rowRefusalReducer, preview?.rowError ? { refused: preview.rowError, offline: false } : NO_REFUSAL);
  const [editing, setEditing] = useState<Editing | null>(() => {
    if (preview?.adding) return { kind: "new", direction: preview.adding };
    const row = preview?.editing ? reasons?.find((r) => r.id === preview.editing) : undefined;
    return row ? { kind: "edit", row } : null;
  });
  const name = (r: { nameAr: string; nameEn: string | null }) => (locale === "en" && r.nameEn ? r.nameEn : r.nameAr);
  const accountName = (r: VoucherReason) => (r.accountCode ? `${r.accountCode} — ${(locale === "en" && r.accountNameEn ? r.accountNameEn : r.accountNameAr) ?? ""}` : "");
  // a refusal of a row action stays until a LATER action succeeds or starts (never next to its own success)
  const rowError = row.offline ? network : message(row.refused ?? undefined);

  async function toggle(r: VoucherReason) {
    dispatch({ type: "start" });
    const res = await rowForm.submit({ companyId, id: r.id, isActive: !r.isActive });
    dispatch({ type: "done", result: res });
    if (res?.ok) { notify.success(r.isActive ? t("stopped") : t("restarted")); refresh(); }
  }

  if (reasons === null) return <Restricted title={t("title")}>{t("restricted")}</Restricted>;
  return (
    <Stack gap="lg">
      <Card>
        <Stack>
          <Heading>{t("title")}</Heading>
          <Text>{t("intro")}</Text>
          {!canManage ? <Text variant="meta">{t("readOnly")}</Text> : null}
          <ErrorAlert error={rowError} refusal={row.offline ? null : row.refused} />
        </Stack>
      </Card>
      {(["issue", "receipt"] as const).map((dir) => {
        const list = reasons.filter((r) => r.direction === dir);
        return (
          <Card key={dir} data-testid={`reasons-${dir}`}>
            <Stack>
              <Heading>{t(dir)}</Heading>
              {list.length === 0 ? <Text variant="meta">{t("empty")}</Text> : (
                <DataTable label={t(dir)} rows={list} rowKey={(r) => r.id} rowState={(r) => (r.isActive ? undefined : "inactive")} rowAttrs={(r) => ({ "data-testid": `reason-${r.nameAr}` })}
                  columns={[
                    { key: "name", header: t("columns.name"), kind: "name", cell: (r) => name(r) },
                    {
                      key: "account", header: t("columns.account"), cell: (r) => (r.accountMapped
                        ? <Stack><Text as="span">{accountName(r) || "✓"}</Text>{!r.usable ? <Text variant="meta" as="span">{t("unusableHint")}</Text> : null}</Stack>
                        : <Stack><Tag>{t("noAccount")}</Tag><Text variant="meta" as="span">{t("noAccountHint")}</Text></Stack>),
                    },
                    { key: "status", header: t("columns.status"), cell: (r) => <StatusBadge tone={r.isActive ? "posted" : "cancelled"}>{r.isActive ? t("active") : t("inactive")}</StatusBadge> },
                    {
                      key: "actions", header: t("columns.actions"), kind: "actions", hidden: !canManage,
                      cell: (r) => (
                        <>
                          <Button variant="ghost" onClick={() => { dispatch({ type: "start" }); setEditing({ kind: "edit", row: r }); }}>{t("edit")}<SrOnly> {r.nameAr}</SrOnly></Button>
                          <Button variant="ghost" disabled={rowForm.pending || settling} onClick={() => void toggle(r)}>{r.isActive ? t("stop") : t("restart")}<SrOnly> {r.nameAr}</SrOnly></Button>
                        </>
                      ),
                    },
                  ]} />
              )}
              {canManage ? <div><Button onClick={() => { dispatch({ type: "start" }); setEditing({ kind: "new", direction: dir }); }}>{t("add")}<SrOnly> — {t(dir)}</SrOnly></Button></div> : null}
            </Stack>
          </Card>
        );
      })}
      {canManage ? (
        <ReasonDialog once={once} key={editing === null ? "closed" : editing.kind === "new" ? `new-${editing.direction}` : editing.row.id} companyId={companyId} editing={editing} accounts={accounts} preview={preview}
          onClose={() => setEditing(null)} onSaved={(again, name) => { setEditing(null); dispatch({ type: "start" }); notify.saved(t("saved"), again, byName(name)); refresh(); }} />
      ) : null}
    </Stack>
  );
}

function ReasonDialog({ companyId, once, editing, accounts, onClose, onSaved, preview }: {
  companyId: string; once: CreateOnce; editing: Editing | null; accounts: ReasonAccountOption[]; onClose: () => void; onSaved: (again: boolean, name: string) => void; preview?: ReasonsPreview;
}) {
  const t = useTranslations("settings.inventory.reasons");
  const e = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const locale = useLocale();
  const router = useRouter();
  const form = useActionForm(saveVoucherReasonAction);
  const { message, fieldErrors } = useErrorMessages();
  const row = editing?.kind === "edit" ? editing.row : null;
  const [nameAr, setNameAr] = useState(row?.nameAr ?? "");
  const [nameEn, setNameEn] = useState(row?.nameEn ?? "");
  const [accountId, setAccountId] = useState(row?.accountId ?? "");
  const [result, setResult] = useErrorState<ActionResult<unknown> | undefined>(editing ? preview?.dialogError : undefined);
  const [local, setLocal] = useState<Record<string, string>>({});
  const server = result ? fieldErrors(result) : form.fields;
  const fields: Record<string, string> = { ...server, ...local };
  const earlier = editing?.kind === "new" ? once.earlierOf(editing.direction) : null;
  const error = earlier ? null : result ? message(result) : form.error;
  // the stored account may be one the helpful filter leaves out (it became unusable): it stays selectable, so the form shows what is stored
  const options = row?.accountId && !accounts.some((a) => a.id === row.accountId)
    ? [{ id: row.accountId, code: row.accountCode ?? "", nameAr: row.accountNameAr ?? "", nameEn: row.accountNameEn ?? null }, ...accounts] : accounts;

  async function onSubmit(ev: FormEvent<HTMLFormElement>) {
    ev.preventDefault();
    const problems: Record<string, string> = {};
    if (nameAr.trim() === "") problems.nameAr = e("field.required");
    setLocal(problems);
    if (Object.keys(problems).length > 0) return;
    setResult(undefined);
    let res;
    if (row) {
      const changes = reasonChanges(row, { nameAr, nameEn, accountId });
      // nothing changed: nothing to send
      if (Object.keys(changes).length === 0) { onClose(); return; }
      res = await form.submit({ companyId, id: row.id, ...changes });
    } else if (editing?.kind === "new") {
      res = await form.submit(once.send({ companyId, direction: editing.direction, nameAr: nameAr.trim(), ...(nameEn.trim() ? { nameEn: nameEn.trim() } : {}), ...(accountId ? { accountId } : {}) }, editing.direction));
    }
    if (editing?.kind === "new" && (once.refused(res, editing.direction) || !res)) router.refresh();
    setResult(res);
    if (res?.ok) onSaved(replayed(res), nameAr.trim());
  }

  return (
    <FormDialog open={editing !== null} title={row ? t("editTitle") : t(editing?.kind === "new" && editing.direction === "receipt" ? "addTitleReceipt" : "addTitleIssue")} onClose={onClose} onSubmit={onSubmit} pending={form.pending} error={error} refusal={result ?? form.refusal} submitLabel={c("save")} cancelLabel={c("cancel")}>
      {row ? <Text variant="meta">{t("directionFixed")}</Text> : <RecordedBefore answer={earlier} />}
      <TextInput label={t("nameAr")} value={nameAr} onChange={(ev) => setNameAr(ev.target.value)} maxLength={80} required error={fields.nameAr} />
      <CodeInput label={t("nameEn")} value={nameEn} onChange={(ev) => setNameEn(ev.target.value)} maxLength={80} error={fields.nameEn} />
      <SearchSelect label={t("account")} hint={t("accountHint")} value={accountId} onChange={setAccountId} error={fields.accountId}
        messages={ui.select} placeholder={t("accountNone")} clearable
        options={options.map((a) => ({ value: a.id, label: locale === "en" && a.nameEn ? a.nameEn : a.nameAr, hint: a.code, keywords: locale === "en" ? a.nameAr : a.nameEn ?? undefined }))} />
      {row && !row.usable && row.accountMapped ? <Alert tone="warning">{t("unusableHint")}</Alert> : null}
    </FormDialog>
  );
}
