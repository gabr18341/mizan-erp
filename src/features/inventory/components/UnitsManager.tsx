"use client";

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
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Switch } from "@/components/ui/inputs";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { UnitRow } from "@/types/inventory";
import { saveUnitAction } from "../actions";
import { nameOf } from "./format";

/** Units of measure (حبة، كرتونة، كيلو): add, rename, stop and restart. A unit's factor lives on each item, so renaming is always safe. */
export function UnitsManager({ companyId, units, canManage, preview }: {
  companyId: string; units: UnitRow[]; canManage: boolean; preview?: { adding?: boolean };
}) {
  const t = useTranslations("inventory.units");
  const te = useTranslations("errors");
  const locale = useLocale();
  const router = useRouter();
  const once = useCreateOnce();
  const toggle = useActionForm(saveUnitAction);
  const [editing, setEditing] = useState<UnitRow | "new" | null>(preview?.adding ? "new" : null);
  const [notice, setNotice] = useState<string | null>(null);

  async function setActive(u: UnitRow, isActive: boolean) {
    setNotice(null);
    const res = await toggle.submit({ companyId, id: u.id, nameAr: u.nameAr, isActive });
    if (res?.ok) { setNotice(isActive ? t("restarted") : t("stopped")); router.refresh(); }
  }

  return (
    <div className="mz-stack mz-stack--lg">
      {notice ? <Banner tone="info">{notice}</Banner> : null}
      {toggle.error ? <Banner tone="error">{toggle.error}</Banner> : null}
      {canManage ? <div><Button variant="primary" onClick={() => { setNotice(null); setEditing("new"); }}>{t("add")}</Button></div> : null}
      <Card>
        {units.length === 0 ? <>{/* D9 (nav N3): who adds them, for a member who reads only */}<p className="mz-body">{t("empty")}</p>{canManage ? null : <Text variant="meta">{t("whoAdds")}</Text>}</> : (
          <div className="mz-table-wrap">
            <table className="mz-table mz-table--dense mz-table--cards">
              <thead>
                <tr>
                  <th scope="col">{t("nameAr")}</th>
                  <th scope="col">{t("nameEn")}</th>
                  <th scope="col">{t("status")}</th>
                  {canManage ? <th scope="col"><span className="mz-sr">{t("actions")}</span></th> : null}
                </tr>
              </thead>
              <tbody>
                {units.map((u) => (
                  <tr key={u.id} className={u.isActive ? "" : "is-inactive"}>
                    <td className="mz-col-name">{nameOf(u, locale)}</td>
                    <td data-label={t("nameEn")}><bdi dir="ltr">{u.nameEn ?? "—"}</bdi></td>
                    <td data-label={t("status")}><StatusBadge tone={u.isActive ? "posted" : "cancelled"}>{u.isActive ? t("active") : t("inactive")}</StatusBadge></td>
                    {canManage ? (
                      <td className="mz-actions-cell">
                        <div className="mz-actions">
                          <Button variant="ghost" onClick={() => { setNotice(null); setEditing(u); }}>{t("edit")}<span className="mz-sr"> {u.nameAr}</span></Button>
                          <Button variant="ghost" disabled={toggle.pending} onClick={() => setActive(u, !u.isActive)}>
                            {u.isActive ? t("stop") : t("restart")}<span className="mz-sr"> {u.nameAr}</span>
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
        <UnitDialog once={once} key={editing === null ? "closed" : editing === "new" ? "new" : editing.id} companyId={companyId} editing={editing}
          onClose={() => setEditing(null)} onSaved={(again) => { setEditing(null); setNotice(again ? te("recorded.before") : t("saved")); router.refresh(); }} />
      ) : null}
    </div>
  );
}

function UnitDialog({ companyId, once, editing, onClose, onSaved }: { companyId: string; once: CreateOnce; editing: UnitRow | "new" | null; onClose: () => void; onSaved: (again: boolean) => void }) {
  const t = useTranslations("inventory.units");
  const c = useTranslations("common");
  const router = useRouter();
  const form = useActionForm(saveUnitAction);
  const unit = editing && editing !== "new" ? editing : null;
  const [nameAr, setNameAr] = useState(unit?.nameAr ?? "");
  const [nameEn, setNameEn] = useState(unit?.nameEn ?? "");
  const [fractions, setFractions] = useState(unit?.allowsFractions ?? false);

  async function onSubmit(e: FormEvent) {
    e.preventDefault();
    const input = {
      companyId, ...(unit ? { id: unit.id } : {}), nameAr,
      nameEn: unit ? (nameEn.trim() === "" ? null : nameEn) : nameEn.trim() || undefined,
      allowsFractions: fractions,
    };
    const res = await form.submit(unit ? input : once.send(input));
    if (!unit && (once.refused(res) || !res)) router.refresh();
    if (res?.ok) onSaved(replayed(res));
  }
  return (
    <Dialog open={editing !== null} onClose={onClose} title={unit ? t("editTitle") : t("addTitle")} closeLabel={c("cancel")}>
      <form onSubmit={onSubmit} className="mz-stack" noValidate>
        {unit ? null : <RecordedBefore answer={once.earlierOf()} />}
        {form.error && (unit || !once.earlierOf()) ? <Banner tone="error">{form.error}</Banner> : null}
        <Field label={t("nameAr")} value={nameAr} onChange={(e) => setNameAr(e.target.value)} required error={form.fields.nameAr} maxLength={60} />
        <Field label={t("nameEn")} value={nameEn} onChange={(e) => setNameEn(e.target.value)} dir="ltr" error={form.fields.nameEn} maxLength={60} />
        <Switch label={t("allowsFractions")} hint={t("allowsFractionsHint")} checked={fractions} onChange={setFractions} />
        <div className="mz-row">
          <Button variant="primary" type="submit" disabled={form.pending}>{c("save")}</Button>
          <Button onClick={onClose}>{c("cancel")}</Button>
        </div>
      </form>
    </Dialog>
  );
}
