"use client";

import { useLocale, useTranslations } from "next-intl";
import { useReducer, useState } from "react";
import type { FormEvent } from "react";
import { ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FormDialog } from "@/components/ui/dialogs";
import { CodeInput, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { EmptyState } from "@/components/ui/states";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { SrOnly } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { NO_REFUSAL, rowRefusalReducer } from "@/lib/hooks/row-refusal";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import type { PartyCategory, PartyCategoryKind } from "@/types/party";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { savePartyCategoryAction } from "../actions";

/**
 * The categories of the customers or of the suppliers (T009): add one, rename it, stop it. None is deleted: a stopped one stays on whom it was given to
 * and is offered to nobody new. The page opens for who manages the parties of that kind; the RPC decides again. `back` = the form that sent the user here.
 */
export function PartyCategories({ companyId, kind, rows, back }: { companyId: string; kind: PartyCategoryKind; rows: PartyCategory[]; back: string | null }) {
  const t = useTranslations("party.categories");
  const c = useTranslations("common");
  const locale = useLocale();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const once = useCreateOnce();
  const rowForm = useActionForm(savePartyCategoryAction);
  const form = useActionForm(savePartyCategoryAction);
  const { message, network, fieldErrors } = useErrorMessages();
  const [refusal, dispatch] = useReducer(rowRefusalReducer, NO_REFUSAL);
  const [editing, setEditing] = useState<PartyCategory | "new" | null>(null);
  const [nameAr, setNameAr] = useState("");
  const [nameEn, setNameEn] = useState("");
  const [result, setResult] = useErrorState<ActionResult<unknown> | undefined>();
  const row = editing === "new" ? null : editing;
  const earlier = row ? null : once.earlierOf();
  const duplicate = !earlier && !!result && !result.ok && result.code === "DUPLICATE";
  const fields = result ? fieldErrors(result) : {};
  const shown = (r: PartyCategory) => (locale === "en" && r.nameEn ? r.nameEn : r.nameAr);

  function open(r: PartyCategory | "new") {
    dispatch({ type: "start" });
    setResult(undefined);
    setNameAr(r === "new" ? "" : r.nameAr);
    setNameEn(r === "new" ? "" : r.nameEn ?? "");
    setEditing(r);
  }
  async function toggle(r: PartyCategory) {
    dispatch({ type: "start" });
    const res = await rowForm.submit({ companyId, id: r.id, isActive: !r.isActive });
    dispatch({ type: "done", result: res });
    if (res?.ok) { notify.success(r.isActive ? t("stopped") : t("restarted")); refresh(); }
  }
  async function save(ev: FormEvent<HTMLFormElement>) {
    ev.preventDefault();
    const ar = nameAr.trim(), en = nameEn.trim();
    if (ar === "") return setResult({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "name_ar", code: "required" }] } });
    if (row && ar === row.nameAr && en === (row.nameEn ?? "")) return setEditing(null);
    setResult(undefined);
    const res = await form.submit(row ? { companyId, id: row.id, nameAr: ar, nameEn: en || null } : once.send({ companyId, kind, nameAr: ar, ...(en ? { nameEn: en } : {}) }));
    if (!row && (once.refused(res) || !res)) refresh();
    setResult(res);
    if (res?.ok) { setEditing(null); notify.saved(t("saved"), replayed(res), byName(ar)); refresh(); }
  }

  return (
    <Stack gap="lg">
      <ErrorAlert error={refusal.offline ? network : message(refusal.refused ?? undefined)} refusal={refusal.offline ? null : refusal.refused} />
      <Actions>
        <Button variant="primary" icon="plus" onClick={() => open("new")}>{t("add")}</Button>
        {back ? <Button variant="ghost" href={back}>{t("back")}</Button> : null}
      </Actions>
      <Card>
        {rows.length === 0 ? <EmptyState>{t("empty")}</EmptyState> : (
          <DataTable label={t(`title.${kind}`)} rows={rows} rowKey={(r) => r.id} rowState={(r) => (r.isActive ? undefined : "inactive")} rowAttrs={(r) => ({ "data-testid": `category-${r.nameAr}` })} columns={[
            { key: "name", header: t("name"), kind: "name", cell: (r) => <bdi>{shown(r)}</bdi> },
            { key: "status", header: t("status"), cell: (r) => <StatusBadge tone={r.isActive ? "posted" : "cancelled"}>{r.isActive ? t("active") : t("inactive")}</StatusBadge> },
            { key: "actions", header: t("actions"), kind: "actions", cell: (r) => (
              <>
                <Button variant="ghost" onClick={() => open(r)}>{c("edit")}<SrOnly> {r.nameAr}</SrOnly></Button>
                <Button variant="ghost" disabled={rowForm.pending || settling} onClick={() => void toggle(r)}>{r.isActive ? t("stop") : t("restart")}<SrOnly> {r.nameAr}</SrOnly></Button>
              </>
            ) },
          ]} />
        )}
      </Card>
      <FormDialog open={editing !== null} title={row ? t("editTitle") : t(`addTitle.${kind}`)} onClose={() => setEditing(null)} onSubmit={save} pending={form.pending}
        error={earlier || Object.keys(fields).length > 0 ? null : duplicate ? t("duplicate") : result ? message(result) : form.error} submitLabel={c("save")} cancelLabel={c("cancel")}>
        {row ? null : <RecordedBefore answer={earlier} />}
        <TextInput label={t("nameAr")} value={nameAr} onChange={(ev) => setNameAr(ev.target.value)} maxLength={80} required error={duplicate ? t("duplicate") : fields.nameAr} />
        <CodeInput label={t("nameEn")} value={nameEn} onChange={(ev) => setNameEn(ev.target.value)} maxLength={80} error={fields.nameEn} />
      </FormDialog>
    </Stack>
  );
}
