"use client";

import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useLocale, useTranslations } from "next-intl";
import { carryReturn } from "@/lib/nav/carry-return";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { RadioGroup, Textarea } from "@/components/ui/inputs";
import { Chip, List } from "@/components/ui/List";
import { Row, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Text } from "@/components/ui/text";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { carryBranch } from "@/lib/branch/current-branch";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { categoryOptions } from "@/lib/inventory/category-tree";
import type { CategoryRow } from "@/types/inventory";
import type { WarehouseOption } from "@/types/stock";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";
import { startCountAction } from "../../actions";
import { isConflict, NO_ERRORS, useDocErrors, useIntentKey, useItemSearch, useSavedBefore } from "./doc-client";
import type { DocErrors } from "./doc-client";
import { nameOf } from "./stock-format";

type Scope = "all" | "category" | "items";

/** Starts a count of one warehouse (stock_count_start): all its stock, one category (and sub-categories) or chosen items. */
function CountStartBody({ companyId, warehouses, branchNames, categories, defaultWarehouseId, chosen, place, preview }: {
  companyId: string; warehouses: WarehouseOption[]; branchNames: Record<string, string>; categories: CategoryRow[]; defaultWarehouseId: string; place: DocumentPlace;
  /** «صحّح الجرد» (T014): the items of the count to correct, chosen already */
  chosen?: { id: string; label: string }[];
  preview?: { errors?: DocErrors; scope?: Scope };
}) {
  const t = useTranslations("inventory.stock.counts");
  const notify = useNotify();
  const tc = useTranslations("inventory.stock.common");
  const savedBefore = useSavedBefore();
  const locale = useLocale();
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const docErrors = useDocErrors();
  const intent = useIntentKey();
  const created = useFormCreated();
  // follows the shell until the scope, an item or the note is edited (Next keeps this page alive)
  const whOf = useSettledChoice(defaultWarehouseId);
  const warehouseId = whOf.value;
  const [scope, setScope] = useState<Scope>(preview?.scope ?? (chosen ? "items" : "all"));
  const [categoryId, setCategoryId] = useState("");
  const [items, setItems] = useState<{ id: string; label: string }[]>(chosen ?? []);
  const [note, setNote] = useState("");
  const [pending, setPending] = useState(false);
  const [errors, setErrors] = useErrorState<DocErrors>(preview?.errors ?? NO_ERRORS);
  const wh = warehouses.find((w) => w.id === warehouseId);
  const search = useItemSearch(companyId, wh?.branchId ?? null);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending) return;
    whOf.settle();
    if (!warehouseId) return setErrors({ ...NO_ERRORS, fields: { warehouse_id: at.chooseWarehouse } });
    setPending(true);
    try {
      const res = await startCountAction({
        companyId, warehouseId, requestId: intent.get(), note,
        categoryId: scope === "category" && categoryId ? categoryId : undefined, itemIds: scope === "items" && items.length ? items.map((i) => i.id) : undefined,
      }).catch(() => undefined);
      if (!res) { setErrors(docErrors(undefined, true)); return; }
      if (!res.ok) {
        if (isConflict(res)) { intent.reset(); setErrors({ ...NO_ERRORS, form: savedBefore(res) }); return; }
        setErrors(docErrors(res)); return;
      }
      intent.reset();
      created(); // the count exists: «جرد جديد» opens on the default warehouse and scope next time (T7-F)
      const made = res.data as { id: string; number?: string };
      const href = carryReturn(carryBranch(`/${companyId}/inventory/counts/${made.id}`, window.location.search), window.location.search);
      notify.success(t("started"), { doc: made.number ? { id: made.id, label: made.number, href } : undefined });
      router.push(href);
    } finally {
      setPending(false);
    }
  }

  // C11 (nav N3): the warehouses page, or who adds one
  if (warehouses.length === 0) return <Alert tone="warning" action={<FixLink fix={{ id: "warehouses" }} />}>{tc("noWarehouse")}</Alert>;
  const scopeError = errors.fields.scope ?? errors.fields.item_ids ?? errors.fields.category_id;
  return (
    <Card>
      <Form onSubmit={submit}>
        {chosen ? <Alert tone="info">{t("correcting")}</Alert> : null}
        <SearchSelect label={tc("warehouse")} messages={ui.select} value={warehouseId} onChange={whOf.choose} onSame={whOf.choose} error={errors.fields.warehouse_id}
          placeholder={at.chooseWarehouse} hint={at.warehouseHint(warehouseId, warehouses)}
          options={warehouses.map((w) => ({ value: w.id, label: `${nameOf(w, locale)} — ${branchNames[w.branchId] ?? ""}` }))} />
        <RadioGroup legend={t("scope.label")} name="count-scope" value={scope} onChange={(v) => { whOf.settle(); setScope(v as Scope); }}
          options={[{ value: "all", label: t("scope.all") }, { value: "category", label: t("scope.category") }, { value: "items", label: t("scope.items") }]}
          errors={[scopeError]} />
        {scope === "category" ? (
          <SearchSelect label={t("category")} messages={ui.select} value={categoryId} onChange={(v) => { whOf.settle(); setCategoryId(v); }} placeholder={t("chooseCategory")} required
            options={categoryOptions(categories.filter((c) => c.isActive), locale)} />
        ) : null}
        {scope === "items" ? (
          <Stack>
            <ItemPicker label={tc("addItem")} hint={tc("pickHint")} query={search.query} onQueryChange={search.setQuery} options={search.options}
              onPick={(o) => { whOf.settle(); setItems((cur) => (cur.some((i) => i.id === o.id) ? cur : [...cur, { id: o.id, label: o.primary }])); search.setQuery(""); }}
              onEnter={(q) => search.enter(q, (it) => { if (it) { whOf.settle(); setItems((cur) => (cur.some((i) => i.id === it.id) ? cur : [...cur, { id: it.id, label: nameOf(it, locale) }])); } })}
              loading={search.loading} loadingLabel={tc("searching")} emptyLabel={tc("noItem")} countLabel={ui.pickerCount} />
            {items.length ? (
              <List variant="chips">
                {items.map((i) => <Chip key={i.id} removeLabel={tc("removeLine", { item: i.label })} onRemove={() => setItems(items.filter((x) => x.id !== i.id))}>{i.label}</Chip>)}
              </List>
            ) : <Text variant="meta">{t("noItems")}</Text>}
          </Stack>
        ) : null}
        <Textarea label={tc("docNote")} value={note} maxLength={400} rows={2} onChange={(e) => { whOf.settle(); setNote(e.target.value); }} />
        <Alert tone="info">{t("capHint")} {t("openHint")}</Alert>
        <ErrorAlert error={errors.form} refusal={errors.refusal} />
        <Row>
          <Button variant="primary" type="submit" pending={pending} pendingLabel={t("starting")}
            disabled={(scope === "category" && !categoryId) || (scope === "items" && items.length === 0)}>{t("start")}</Button>
        </Row>
      </Form>
    </Card>
  );
}

/** CountStart that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). A refused start keeps the chosen scope. */
export function CountStart(props: Parameters<typeof CountStartBody>[0]) {
  return <FreshForm><CountStartBody {...props} /></FreshForm>;
}
