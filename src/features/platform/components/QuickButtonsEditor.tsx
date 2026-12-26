"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { ErrorAlert, FieldError } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { SavedByButtons } from "@/components/ui/Form";
import { Card } from "@/components/ui/Card";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { Select, TextInput } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Actions, Panel, Row, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useItemSearch } from "@/features/inventory/components/stock/doc-client";
import { startUnit } from "@/lib/inventory/start-unit";
import type { LookupItem } from "@/types/inventory";
import type { QuickButton } from "@/types/platform";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { setQuickButtonsAction } from "../actions";
import { MAX_QUICK_BUTTONS, moveButton, quickErrorsOf } from "./terminal-model";

type Edit = QuickButton & { labelText: string };
const toEdit = (b: QuickButton): Edit => ({ ...b, labelText: b.label ?? "" });

/**
 * «الأزرار السريعة» of the till, per branch (nav round N4 item 6; pos_quick_buttons_set, terminals.manage): pick items and their units, a short
 * label, the order (up / down), at most 30. Saving replaces the branch's list; the devices get it at their next refresh. A member who cannot
 * read the branch's buttons (pos.use) is not offered the editor, so a save never wipes buttons he could not see.
 */
export function QuickButtonsEditor({ companyId, branches, buttons, canRead }: {
  companyId: string; branches: { id: string; name: string }[]; buttons: Record<string, QuickButton[]>; canRead: boolean;
}) {
  const t = useTranslations("settings.quick");
  const tq = useTranslations("settings.quick.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const locale = useLocale();
  const router = useRouter();
  const notify = useNotify();
  const form = useActionForm(setQuickButtonsAction);
  const [branchId, setBranchId] = useState(branches[0]?.id ?? "");
  const [list, setList] = useState<Edit[]>((buttons[branches[0]?.id ?? ""] ?? []).map(toEdit));
  const [errors, setErrors] = useErrorState<{ form: string | null; lines: Record<number, string> }>({ form: null, lines: {} });
  const search = useItemSearch(companyId, branchId || null, undefined, "sale");

  if (!canRead) return <Card><Stack><Heading>{t("title")}</Heading><Text variant="meta">{t("cannotRead")}</Text></Stack></Card>;
  if (branches.length === 0) return null;

  function change(next: Edit[]) { setErrors({ form: null, lines: {} }); setList(next); }

  function chooseBranch(id: string) {
    setBranchId(id);
    change((buttons[id] ?? []).map(toEdit));
  }

  function add(item: LookupItem | null) {
    if (!item || list.length >= MAX_QUICK_BUTTONS) return;
    const base = startUnit(item, "sale"); // T009: the item's default sale unit, else its base unit
    change([...list, { itemId: item.id, itemUnitId: base?.itemUnitId ?? null, label: null, labelText: "", code: item.code,
      name: locale === "en" && item.nameEn ? item.nameEn : item.nameAr, itemActive: true, units: item.units.map((u) => ({ id: u.itemUnitId, name: u.nameAr })) }]);
    search.setQuery("");
  }

  async function save() {
    const res = await form.submit({ companyId, branchId, buttons: list.map((b) => ({ itemId: b.itemId, ...(b.itemUnitId ? { itemUnitId: b.itemUnitId } : {}),
      ...(b.labelText.trim() ? { label: b.labelText.trim() } : {}) })) });
    if (res?.ok) { notify.success(t("saved"), { key: "settings" }); router.refresh(); return; }
    setErrors(res ? quickErrorsOf(tq, te, res) : { form: form.error, lines: {} });
  }

  return (
    <SavedByButtons>
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        <Text>{t("intro")}</Text>
        {branches.length > 1 ? <SearchSelect label={t("branch")} messages={ui.select} value={branchId} onChange={chooseBranch} options={branches.map((b) => ({ value: b.id, label: b.name }))} /> : null}
        <ErrorAlert error={errors.form ?? (form.requestFailed ? form.error : null)} />
        {list.length === 0 ? <Text variant="meta">{t("empty")}</Text> : list.map((b, i) => (
          <Panel key={`${b.itemId}:${b.itemUnitId ?? ""}:${i}`} data-testid={`quick-${i + 1}`}>
            <Stack>
              <Text><bdi>{t("button", { n: i + 1, name: b.name })}</bdi> <bdi dir="ltr">{b.code}</bdi>{b.itemActive ? "" : ` — ${t("inactive")}`}</Text>
              <Row>
                {b.units.length > 1 ? (
                  <Select label={t("unit", { n: i + 1 })} value={b.itemUnitId ?? ""} onChange={(e) => change(list.map((x, j) => (j === i ? { ...x, itemUnitId: e.target.value || null } : x)))}
                    options={[...(b.itemUnitId ? [] : [{ value: "", label: t("defaultUnit") }]), ...b.units.map((u) => ({ value: u.id, label: u.name }))]} />
                ) : null}
                <TextInput label={t("label", { n: i + 1 })} maxLength={40} value={b.labelText} placeholder={b.name.slice(0, 40)}
                  onChange={(e) => change(list.map((x, j) => (j === i ? { ...x, labelText: e.target.value } : x)))} />
              </Row>
              <FieldError>{errors.lines[i + 1]}</FieldError>
              <Actions>
                <Button variant="ghost" type="button" disabled={i === 0} onClick={() => change(moveButton(list, i, -1))}>{t("up", { n: i + 1 })}</Button>
                <Button variant="ghost" type="button" disabled={i === list.length - 1} onClick={() => change(moveButton(list, i, 1))}>{t("down", { n: i + 1 })}</Button>
                <Button variant="ghost" type="button" onClick={() => change(list.filter((_, j) => j !== i))}>{t("remove", { n: i + 1 })}</Button>
              </Actions>
            </Stack>
          </Panel>
        ))}
        {list.length < MAX_QUICK_BUTTONS ? (
          <ItemPicker label={t("add")} hint={t("addHint", { count: list.length, max: MAX_QUICK_BUTTONS })} query={search.query} onQueryChange={search.setQuery}
            options={search.options} onPick={(o) => add(search.byId(o.id))} onEnter={(code) => search.enter(code, add)} loading={search.loading}
            loadingLabel={t("searching")} emptyLabel={t("noItem")} countLabel={ui.pickerCount} />
        ) : <Text variant="meta">{t("full", { max: MAX_QUICK_BUTTONS })}</Text>}
        <Actions><Button variant="primary" type="button" data-saves pending={form.pending} onClick={() => void save()}>{t("save")}</Button></Actions>
      </Stack>
    </Card>
    </SavedByButtons>
  );
}
