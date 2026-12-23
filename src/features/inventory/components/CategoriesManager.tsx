"use client";

import { recordedIn } from "@/lib/actions/recorded-read";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import type { CreateOnce } from "@/lib/hooks/useCreateOnce";
import { Text } from "@/components/ui/text";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { categoryOptions, flattenTree, subtreeIds } from "@/lib/inventory/category-tree";
import type { CategoryRow } from "@/types/inventory";
import { saveCategoryAction } from "../actions";
import { nameOf } from "./format";

type Editing = { mode: "add"; parentId: string | null } | { mode: "edit"; cat: CategoryRow };

/** Item categories as an indented tree: add (also under a category), rename, move, stop and restart. The RPC refuses cycles and stopping a category in use. */
export function CategoriesManager({ companyId, categories, canManage, preview }: {
  companyId: string; categories: CategoryRow[]; canManage: boolean; preview?: { editing?: Editing; error?: string };
}) {
  const t = useTranslations("inventory.categories");
  const te = useTranslations("errors");
  const locale = useLocale();
  const router = useRouter();
  const once = useCreateOnce();
  const toggle = useActionForm(saveCategoryAction);
  const [editing, setEditing] = useState<Editing | null>(preview?.editing ?? null);
  const [notice, setNotice] = useState<string | null>(null);
  const rows = flattenTree(categories);

  async function setActive(cat: CategoryRow, isActive: boolean) {
    setNotice(null);
    const res = await toggle.submit({ companyId, id: cat.id, nameAr: cat.nameAr, isActive });
    if (res?.ok) { setNotice(isActive ? t("restarted") : t("stopped")); router.refresh(); }
  }

  return (
    <div className="mz-stack mz-stack--lg">
      {notice ? <Banner tone="info">{notice}</Banner> : null}
      {toggle.error || preview?.error ? <Banner tone="error">{toggle.error ?? preview?.error}</Banner> : null}
      {canManage ? <div><Button variant="primary" onClick={() => { setNotice(null); setEditing({ mode: "add", parentId: null }); }}>{t("add")}</Button></div> : null}
      <Card>
        {rows.length === 0 ? <>{/* D9 (nav N3): who adds them, for a member who reads only */}<p className="mz-body">{t("empty")}</p>{canManage ? null : <Text variant="meta">{t("whoAdds")}</Text>}</> : (
          <div>
            {rows.map(({ cat, depth }) => (
              <div key={cat.id} className={`mz-tree-row${cat.isActive ? "" : " is-inactive"}`}>
                <span style={{ paddingInlineStart: `${depth * 20}px` }}>
                  <span className={depth === 0 ? "mz-tree__group" : undefined}>{nameOf(cat, locale)}</span>
                  {!cat.isActive ? <> <StatusBadge tone="cancelled">{t("inactive")}</StatusBadge></> : null}
                </span>
                {canManage ? (
                  <div className="mz-actions">
                    <Button variant="ghost" onClick={() => { setNotice(null); setEditing({ mode: "edit", cat }); }}>{t("edit")}<span className="mz-sr"> {cat.nameAr}</span></Button>
                    {cat.isActive ? <Button variant="ghost" onClick={() => { setNotice(null); setEditing({ mode: "add", parentId: cat.id }); }}>{t("addChild")}<span className="mz-sr"> {cat.nameAr}</span></Button> : null}
                    <Button variant="ghost" disabled={toggle.pending} onClick={() => setActive(cat, !cat.isActive)}>
                      {cat.isActive ? t("stop") : t("restart")}<span className="mz-sr"> {cat.nameAr}</span>
                    </Button>
                  </div>
                ) : null}
              </div>
            ))}
          </div>
        )}
      </Card>
      {canManage ? (
        <CategoryDialog once={once} key={editing ? (editing.mode === "edit" ? editing.cat.id : `new-${editing.parentId ?? ""}`) : "closed"}
          companyId={companyId} categories={categories} editing={editing} onClose={() => setEditing(null)}
          onSaved={(again) => { setEditing(null); setNotice(again ? te("recorded.before") : t("saved")); router.refresh(); }} />
      ) : null}
    </div>
  );
}

function CategoryDialog({ companyId, once, categories, editing, onClose, onSaved }: {
  companyId: string; once: CreateOnce; categories: CategoryRow[]; editing: Editing | null; onClose: () => void; onSaved: (again: boolean) => void;
}) {
  const t = useTranslations("inventory.categories");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const locale = useLocale();
  const router = useRouter();
  const form = useActionForm(saveCategoryAction);
  const cat = editing?.mode === "edit" ? editing.cat : null;
  const [nameAr, setNameAr] = useState(cat?.nameAr ?? "");
  const [nameEn, setNameEn] = useState(cat?.nameEn ?? "");
  const [parentId, setParentId] = useState(cat ? cat.parentId ?? "" : editing?.mode === "add" ? editing.parentId ?? "" : "");
  const blocked = new Set(cat ? subtreeIds(categories, cat.id) : []);

  async function onSubmit(e: FormEvent) {
    e.preventDefault();
    const input = {
      companyId, ...(cat ? { id: cat.id } : {}), nameAr, nameEn: cat ? (nameEn.trim() === "" ? null : nameEn) : nameEn.trim() || undefined,
      parentId: cat ? (parentId || null) : parentId || undefined,
    };
    const res = await form.submit(cat ? input : once.send(input));
    if (!cat && (once.refused(res) || !res)) router.refresh();
    if (res?.ok) onSaved(replayed(res));
  }

  return (
    <Dialog open={editing !== null} onClose={onClose} title={cat ? t("editTitle") : t("addTitle")} closeLabel={c("cancel")}>
      <form onSubmit={onSubmit} className="mz-stack" noValidate>
        {cat ? null : <RecordedBefore answer={once.earlierOf()} about={categories.find((x) => x.id === recordedIn(once.earlierOf() ?? undefined)?.of)?.nameAr} />}
        {form.error && (cat || !once.earlierOf()) ? <Banner tone="error">{form.error}</Banner> : null}
        <Field label={t("nameAr")} value={nameAr} onChange={(e) => setNameAr(e.target.value)} required error={form.fields.nameAr} maxLength={120} />
        <Field label={t("nameEn")} value={nameEn} onChange={(e) => setNameEn(e.target.value)} dir="ltr" error={form.fields.nameEn} maxLength={120} />
        {/* a category cannot move under itself or one of its own sub-categories: those are left out */}
        <SearchSelect label={t("parent")} messages={ui.select} value={parentId} onChange={setParentId} error={form.fields.parentId}
          placeholder={t("noParent")} clearable
          options={categoryOptions(categories.filter((x) => x.isActive || x.id === parentId), locale).filter((o) => !blocked.has(o.value))} />
        <div className="mz-row">
          <Button variant="primary" type="submit" disabled={form.pending}>{c("save")}</Button>
          <Button onClick={onClose}>{c("cancel")}</Button>
        </div>
      </form>
    </Dialog>
  );
}
