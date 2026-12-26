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
import { Tag } from "@/components/ui/Tag";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Checkbox, CodeInput, TextInput } from "@/components/ui/inputs";
import { Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { EmptyState } from "@/components/ui/states";
import { Heading, SrOnly, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { NO_REFUSAL, rowRefusalReducer } from "@/lib/hooks/row-refusal";
import type { ActionResult } from "@/lib/actions/result";
import type { BranchRow, WarehouseRow } from "@/types/platform";
import { upsertWarehouseAction } from "../actions";
import { changedWarehouseFields, CODE_PATTERN, groupByBranch, isDuplicateCode } from "./warehouses-model";
import { andThen } from "@/lib/text/and-then";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

type BranchRef = Pick<BranchRow, "id" | "code" | "nameAr" | "nameEn" | "isActive">;
type Editing = { kind: "new"; branchId: string } | { kind: "edit"; row: WarehouseRow };

/** Design preview only: open the dialog at once and/or show an error the way a refused save would. */
export type WarehousesPreview = { adding?: boolean; editing?: string; dialogError?: ActionResult<never>; rowError?: ActionResult<never> };

/**
 * The warehouses of the company by branch (INVENTORY section). Everyone with inventory access reads the list; only a member with
 * settings.manage (`canManage`) sees the add, edit, stop and default controls, and the RPC (warehouse_upsert) decides every change.
 * `current` is the shell's current branch (R42): the list shows that branch only, and a new warehouse starts in `defaultBranch`.
 */
export function WarehousesManager({ companyId, branches, warehouses, canManage, current, defaultBranch, preview }: {
  companyId: string; branches: BranchRef[]; warehouses: WarehouseRow[]; canManage: boolean;
  current: string | null; defaultBranch: string | null; preview?: WarehousesPreview;
}) {
  const t = useTranslations("inventory.warehouses");
  const te = useTranslations("errors");
  const tb = useTranslations("branchScope");
  const locale = useLocale();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const { message, network } = useErrorMessages();
  const once = useCreateOnce();
  const rowForm = useActionForm(upsertWarehouseAction);
  const [row, dispatch] = useReducer(rowRefusalReducer, preview?.rowError ? { refused: preview.rowError, offline: false } : NO_REFUSAL);
  /** the last one saved is in another branch than the list below shows: why it is not there (R42), as long as that is so */
  const [away, setAway] = useState<{ text: string; branch: string } | null>(null);
  const [editing, setEditing] = useState<Editing | null>(() => {
    if (preview?.adding && defaultBranch) return { kind: "new", branchId: defaultBranch };
    const row = preview?.editing ? warehouses.find((w) => w.id === preview.editing) : undefined;
    return row ? { kind: "edit", row } : null;
  });

  const branchName = (b: Pick<BranchRef, "nameAr" | "nameEn">) => (locale === "en" && b.nameEn ? b.nameEn : b.nameAr);
  const groups = groupByBranch(branches, warehouses, current);
  const activeBranches = branches.filter((b) => b.isActive);
  const canAdd = canManage && activeBranches.length > 0;
  // with no warehouse at all the empty state carries the one add button (M1: never two)
  const emptyCompany = warehouses.length === 0 && !current;
  const rowError = row.offline ? network : message(row.refused ?? undefined);

  async function patch(w: WarehouseRow, body: { isActive?: boolean; isDefaultSales?: boolean }, done: string) {
    dispatch({ type: "start" });
    const res = await rowForm.submit({ companyId, id: w.id, ...body });
    dispatch({ type: "done", result: res });
    if (res?.ok) { notify.success(done); refresh(); }
  }

  const awayIn = away && current && away.branch !== current ? branches.find((b) => b.id === away.branch) : undefined;
  const startAdd = (branchId: string) => { dispatch({ type: "start" }); setEditing({ kind: "new", branchId }); };
  const nameOfWarehouse = (w: WarehouseRow) => (locale === "en" && w.nameEn ? w.nameEn : w.nameAr);

  return (
    <Stack gap="lg">
      <ErrorAlert error={rowError} refusal={row.offline ? null : row.refused} />
      {away && awayIn ? <Alert tone="info"><span data-testid="saved-elsewhere">{andThen(away.text, tb("elsewhere", { branch: branchName(awayIn) }))}</span></Alert> : null}
      {canAdd && defaultBranch && !emptyCompany ? <div><Button variant="primary" onClick={() => startAdd(defaultBranch)}>{t("add")}</Button></div> : null}
      {!canManage ? <Text variant="meta">{t("readOnly")}</Text> : null}
      {emptyCompany ? (
        <Card>
          <EmptyState action={canAdd && defaultBranch ? <div><Button variant="primary" onClick={() => startAdd(defaultBranch)}>{t("add")}</Button></div> : undefined}>
            {canManage ? t("emptyManage") : t("empty")}
          </EmptyState>
        </Card>
      ) : null}
      {emptyCompany ? null : groups.map(({ branch, warehouses: list }) => (
        <Card key={branch.id} data-testid={`branch-${branch.id}`}>
          <Stack>
            <Heading>{branchName(branch)}{branch.isActive ? null : <> <Tag>{t("branchInactive")}</Tag></>}</Heading>
            {list.length === 0 ? (
              <EmptyState action={canManage && branch.isActive ? <div><Button onClick={() => startAdd(branch.id)}>{t("add")}<SrOnly> {branchName(branch)}</SrOnly></Button></div> : undefined}>
                {canManage && branch.isActive ? t("emptyBranchManage") : t("emptyBranch")}
              </EmptyState>
            ) : (
              <DataTable
                label={branchName(branch)}
                rows={list}
                rowKey={(w) => w.id}
                rowState={(w) => (w.isActive ? undefined : "inactive")}
                rowAttrs={(w) => ({ "data-testid": `warehouse-${w.code}` })}
                columns={[
                  { key: "code", header: t("code"), cell: (w) => <bdi dir="ltr">{w.code}</bdi> },
                  { key: "name", header: t("name"), kind: "name", cell: (w) => nameOfWarehouse(w) },
                  { key: "default", header: t("defaultColumn"), cell: (w) => (w.isDefaultSales ? <StatusBadge tone="posted">{t("defaultBadge")}</StatusBadge> : "—") },
                  { key: "status", header: t("status"), cell: (w) => <StatusBadge tone={w.isActive ? "posted" : "cancelled"}>{w.isActive ? t("active") : t("inactive")}</StatusBadge> },
                  {
                    key: "actions", header: t("actions"), kind: "actions", hidden: !canManage,
                    cell: (w) => (
                      <>
                        <Button variant="ghost" onClick={() => { dispatch({ type: "start" }); setEditing({ kind: "edit", row: w }); }}>{t("edit")}<SrOnly> {w.nameAr}</SrOnly></Button>
                        {w.isActive && !w.isDefaultSales ? (
                          <Button variant="ghost" disabled={rowForm.pending || settling} onClick={() => patch(w, { isDefaultSales: true }, t("madeDefault", { name: nameOfWarehouse(w) }))}>
                            {t("setDefault")}<SrOnly> {w.nameAr}</SrOnly>
                          </Button>
                        ) : null}
                        <Button variant="ghost" disabled={rowForm.pending || settling} onClick={() => patch(w, { isActive: !w.isActive }, w.isActive ? t("stopped") : t("restarted"))}>
                          {w.isActive ? t("stop") : t("restart")}<SrOnly> {w.nameAr}</SrOnly>
                        </Button>
                      </>
                    ),
                  },
                ]}
              />
            )}
          </Stack>
        </Card>
      ))}
      {canManage ? (
        <WarehouseDialog once={once}
          key={editing === null ? "closed" : editing.kind === "new" ? `new-${editing.branchId}` : editing.row.id}
          companyId={companyId} editing={editing} branches={activeBranches} branchName={branchName} preview={preview}
          onClose={() => setEditing(null)}
          onSaved={(again, branchId, name) => {
            setEditing(null); dispatch({ type: "start" }); refresh();
            setAway({ text: t("saved"), branch: branchId });
            if (again) notify.warning(te("recorded.before"), byName(name), { op: "before" }); else notify.success(t("saved"));
          }}
        />
      ) : null}
    </Stack>
  );
}

function WarehouseDialog({ companyId, once, editing, branches, branchName, onClose, onSaved, preview }: {
  companyId: string; once: CreateOnce; editing: Editing | null; branches: BranchRef[]; branchName: (b: Pick<BranchRef, "nameAr" | "nameEn">) => string;
  onClose: () => void; onSaved: (again: boolean, branchId: string, name: string) => void; preview?: WarehousesPreview;
}) {
  const ui = useUiMessages();
  const t = useTranslations("inventory.warehouses");
  const e = useTranslations("errors");
  const c = useTranslations("common");
  const router = useRouter();
  const form = useActionForm(upsertWarehouseAction);
  const { message, fieldErrors } = useErrorMessages();
  const row = editing?.kind === "edit" ? editing.row : null;
  const [branchId, setBranchId] = useState(editing?.kind === "new" ? editing.branchId : "");
  const [code, setCode] = useState(row?.code ?? "");
  const [nameAr, setNameAr] = useState(row?.nameAr ?? "");
  const [nameEn, setNameEn] = useState(row?.nameEn ?? "");
  const [address, setAddress] = useState(row?.address ?? "");
  const [isDefaultSales, setIsDefaultSales] = useState(row?.isDefaultSales ?? false);
  const [isActive, setIsActive] = useState(row?.isActive ?? true);
  const [result, setResult] = useErrorState<ActionResult<unknown> | undefined>(editing ? preview?.dialogError : undefined);
  const [local, setLocal] = useState<Record<string, string>>({});

  const made = !row && once.earlierOf() !== null;
  const duplicate = !made && isDuplicateCode(result);
  const server = result ? fieldErrors(result) : form.fields;
  const fields: Record<string, string> = { ...server, ...(duplicate ? { code: t("duplicateCode") } : {}), ...local };
  const error = result ? (duplicate ? t("duplicateCode") : message(result)) : form.error;

  async function onSubmit(ev: FormEvent<HTMLFormElement>) {
    ev.preventDefault();
    // light checks first, so an empty or malformed field gets its own sentence; the RPC remains the authority
    const problems: Record<string, string> = {};
    if (!row && !branchId) problems.branchId = e("field.required");
    if (code.trim() === "") problems.code = e("field.required");
    else if (!new RegExp(`^${CODE_PATTERN}$`).test(code.trim())) problems.code = t("codeInvalid");
    if (nameAr.trim() === "") problems.nameAr = e("field.required");
    setLocal(problems);
    if (Object.keys(problems).length > 0) return;
    setResult(undefined);
    const typed = { code, nameAr, nameEn, address, isDefaultSales, isActive };
    // an edit sends only the changed fields (M3); nothing changed = nothing to send
    const changes = row ? changedWarehouseFields(row, typed) : null;
    if (row && changes && Object.keys(changes).length === 0) { onClose(); return; }
    const res = await form.submit(row
      ? { companyId, id: row.id, ...changes }
      : once.send({ companyId, branchId, code: code.trim(), nameAr: nameAr.trim(), nameEn: nameEn.trim() || undefined, address: address.trim() || undefined, isDefaultSales, isActive }));
    if (!row && (once.refused(res) || !res)) router.refresh();
    setResult(res);
    if (res?.ok) onSaved(replayed(res), row?.branchId ?? branchId, nameAr.trim());
  }

  return (
    <FormDialog open={editing !== null} title={row ? t("editTitle") : t("addTitle")} onClose={onClose} onSubmit={onSubmit}
      pending={form.pending} error={made ? null : error} submitLabel={c("save")} cancelLabel={c("cancel")}>
      {row ? null : <RecordedBefore answer={once.earlierOf()} />}
      {row ? (
        <Text variant="meta">{t("branchFixed", { branch: branchName(branches.find((b) => b.id === row.branchId) ?? { nameAr: "—", nameEn: null }) })}</Text>
      ) : (
        <SearchSelect label={t("branch")} messages={ui.select} value={branchId} onChange={setBranchId} error={fields.branchId} required
          placeholder={t("chooseBranch")} options={branches.map((b) => ({ value: b.id, label: branchName(b) }))} />
      )}
      <CodeInput label={t("code")} hint={t("codeHint")} value={code} onChange={(ev) => setCode(ev.target.value)} maxLength={20} required error={fields.code} />
      <TextInput label={t("nameAr")} value={nameAr} onChange={(ev) => setNameAr(ev.target.value)} maxLength={120} required error={fields.nameAr} />
      <CodeInput label={t("nameEn")} value={nameEn} onChange={(ev) => setNameEn(ev.target.value)} maxLength={120} error={fields.nameEn} />
      <TextInput label={t("address")} hint={t("addressHint")} value={address} onChange={(ev) => setAddress(ev.target.value)} maxLength={300} error={fields.address} />
      <Checkbox label={t("isDefaultSales")} checked={isDefaultSales} onChange={(ev) => setIsDefaultSales(ev.target.checked)} error={fields.isDefaultSales} />
      <Text variant="meta">{t("defaultHint")}</Text>
      {row?.isDefaultSales ? <Alert tone="info">{t("defaultWarning")}</Alert> : null}
      <Checkbox label={t("isActive")} checked={isActive} onChange={(ev) => setIsActive(ev.target.checked)} error={fields.isActive} />
      {isActive ? null : <Alert tone="info">{t("inactiveHint")}</Alert>}
    </FormDialog>
  );
}
