"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Checkbox, Select, Textarea } from "@/components/ui/inputs";
import { Columns, Row, StickyBar, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { WarehouseOption } from "@/types/stock";
import { saveTransferAction } from "../../actions";
import { DocLinesEditor } from "./DocLinesEditor";
import type { EditorLine } from "./DocLinesEditor";
import { isConflict, NO_ERRORS, useDocErrors, useIntentKey } from "./doc-client";
import type { DocErrors } from "./doc-client";
import { docSignature, linePayloads } from "./stock-model";
import { useReportDraft } from "./DraftScope";
import type { LineProblem } from "./stock-model";
import { nameOf } from "./stock-format";

export type TransferDraftValues = { id?: string; sourceWarehouseId: string; destWarehouseId: string; staged: boolean; note: string; lines: EditorLine[] };

/**
 * A transfer draft: from which warehouse to which, the lines, a note. Only normal warehouses are offered (goods in transit is a
 * company-level state, not a warehouse). Saving creates or replaces the draft (stock_transfer_save_draft); nothing moves until it is
 * sent. The source defaults to a warehouse of the shell's current branch (R42).
 */
export function TransferEditor({ companyId, warehouses, destinations, crossBranchHidden, branchNames, initial, canSave, preview }: {
  companyId: string; warehouses: WarehouseOption[];
  /** Where it may go (stockService.transferDestinations: the integration point of migration 12's names-only read). */
  destinations: WarehouseOption[];
  /** The member is limited to some branches, so other branches' warehouses are not listed (I-4): say so. */
  crossBranchHidden: boolean;
  branchNames: Record<string, string>; initial: TransferDraftValues; canSave: boolean;
  preview?: { problems?: Record<string, LineProblem>; errors?: DocErrors };
}) {
  const t = useTranslations("inventory.stock.transfers");
  const tc = useTranslations("inventory.stock.common");
  const locale = useLocale();
  const router = useRouter();
  const docErrors = useDocErrors();
  const intent = useIntentKey();
  const [v, setV] = useState(initial);
  const [problems, setProblems] = useState<Record<string, LineProblem>>(preview?.problems ?? {});
  const [errors, setErrors] = useState<DocErrors>(preview?.errors ?? NO_ERRORS);
  const [pending, setPending] = useState(false);
  const [saved, setSaved] = useState<string | null>(null);

  const src = warehouses.find((w) => w.id === v.sourceWarehouseId);
  const dst = destinations.find((w) => w.id === v.destWarehouseId);
  const head = (x: TransferDraftValues) => ({ src: x.sourceWarehouseId, dst: x.destWarehouseId, staged: x.staged, note: x.note });
  const savedSig = docSignature(head(initial), initial.lines);
  // a new document has nothing stored yet: nothing to compare
  useReportDraft(initial.id ? docSignature(head(v), v.lines) : savedSig, savedSig);
  const sameBranch = !!src && !!dst && src.branchId === dst.branchId;
  const whOption = (w: WarehouseOption) => ({ value: w.id, label: `${nameOf(w, locale)} — ${branchNames[w.branchId] ?? ""}` });

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending) return;
    setSaved(null);
    const lines = linePayloads(v.lines);
    if (!lines.ok) { setProblems(lines.problems); return; }
    setProblems({});
    setPending(true);
    try {
      const res = await saveTransferAction({
        companyId, id: v.id, requestId: v.id ? undefined : intent.get(), sourceWarehouseId: v.sourceWarehouseId, destWarehouseId: v.destWarehouseId,
        note: v.note, staged: sameBranch ? v.staged : undefined, lines: lines.lines,
      }).catch(() => undefined);
      if (!res) { setErrors(docErrors(undefined, true)); return; }
      if (!res.ok) {
        if (isConflict(res)) { intent.reset(); setErrors({ ...NO_ERRORS, form: tc("requestConflict") }); return; }
        setErrors(docErrors(res)); return;
      }
      setErrors(NO_ERRORS);
      intent.reset();
      const d = res.data as { id: string; number: string };
      if (v.id) { setSaved(t("saved", { number: d.number })); router.refresh(); }
      else router.push(hrefWithBranch(`/${companyId}/inventory/transfers/${d.id}`, src?.branchId ?? null));
    } finally {
      setPending(false);
    }
  }

  if (warehouses.length === 0) return <Text>{tc("noWarehouse")}</Text>;
  return (
    <Form onSubmit={submit}>
      <Card>
        <Stack>
          <Columns>
            <Select label={tc("fromWarehouse")} value={v.sourceWarehouseId} disabled={!canSave} error={errors.fields.source_warehouse_id}
              onChange={(e) => setV((cur) => ({ ...cur, sourceWarehouseId: e.target.value, destWarehouseId: cur.destWarehouseId === e.target.value ? "" : cur.destWarehouseId }))}
              options={warehouses.map(whOption)} />
            <Select label={tc("toWarehouse")} value={v.destWarehouseId} disabled={!canSave} error={errors.fields.dest_warehouse_id}
              onChange={(e) => setV((cur) => ({ ...cur, destWarehouseId: e.target.value }))}>
              <option value="">—</option>
              {destinations.filter((w) => w.id !== v.sourceWarehouseId).map((w) => { const o = whOption(w); return <option key={o.value} value={o.value}>{o.label}</option>; })}
            </Select>
          </Columns>
          {crossBranchHidden ? <Alert tone="info">{t("crossBranchHidden")}</Alert> : null}
          {sameBranch ? (
            <Stack>
              <Text variant="meta">{t("sameBranchHint")}</Text>
              <Checkbox label={t("staged")} checked={v.staged} disabled={!canSave} onChange={(e) => setV((cur) => ({ ...cur, staged: e.target.checked }))} />
            </Stack>
          ) : null}
          <Textarea label={tc("docNote")} value={v.note} maxLength={400} rows={2} disabled={!canSave} error={errors.fields.note} onChange={(e) => setV((cur) => ({ ...cur, note: e.target.value }))} />
        </Stack>
      </Card>
      <Card>
        <Stack>
          <Heading>{tc("lines")}</Heading>
          <DocLinesEditor companyId={companyId} branchId={src?.branchId ?? null} warehouseId={v.sourceWarehouseId} lines={v.lines}
            onChange={(update) => setV((cur) => ({ ...cur, lines: update(cur.lines) }))} problems={problems} serverErrors={errors.lines} disabled={!canSave} label={tc("lines")} />
        </Stack>
      </Card>
      <ErrorAlert error={errors.form} />
      {saved ? <Text>{saved}</Text> : null}
      {canSave ? (
        <StickyBar>
          <Row>
            <Button variant="primary" type="submit" pending={pending} pendingLabel={t("saving")} disabled={!v.destWarehouseId || v.lines.length === 0}>{t("save")}</Button>
          </Row>
        </StickyBar>
      ) : null}
    </Form>
  );
}
