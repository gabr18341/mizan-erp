"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { BranchRow } from "@/types/platform";
import { upsertBranchAction } from "../actions";

// Blank optional field: clear it when editing (null), leave the key out when creating (undefined).
const optional = (v: FormDataEntryValue | null, editing: boolean) => {
  const s = String(v ?? "").trim();
  return s === "" ? (editing ? null : undefined) : s;
};

export function BranchesManager({ companyId, branches }: { companyId: string; branches: BranchRow[] }) {
  const t = useTranslations("settings.branches");
  const s = useTranslations("status.branch");
  const f = useTranslations("fields");
  const c = useTranslations("common");
  const te = useTranslations("errors");
  const locale = useLocale();
  const router = useRouter();
  const once = useCreateOnce();
  const form = useActionForm(upsertBranchAction);
  const [editing, setEditing] = useState<BranchRow | null>(null);
  const [saved, setSaved] = useState<"saved" | "again" | null>(null);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    // kept before the await: React clears the event's currentTarget once the handler has returned, and a null form here threw before
    // router.refresh() (the list kept the old values after «حُفظ الفرع»)
    const formEl = e.currentTarget;
    const data = new FormData(formEl);
    setSaved(null);
    const input = {
      companyId,
      id: editing?.id,
      code: String(data.get("code") ?? "").trim() || undefined,
      nameAr: String(data.get("nameAr")),
      nameEn: optional(data.get("nameEn"), !!editing),
      address: optional(data.get("address"), !!editing),
      city: optional(data.get("city"), !!editing),
      phone: optional(data.get("phone"), !!editing),
      isActive: editing ? data.get("isActive") === "on" : undefined,
      // nav round N4 item 4: blank = no limit (0: every discount needs an approval); on a new branch blank leaves it out
      maxDiscountPct: optional(data.get("maxDiscountPct"), !!editing),
    };
    const res = await form.submit(editing ? input : once.send(input));
    if (!editing && (once.refused(res) || !res)) router.refresh();
    if (res?.ok) {
      setSaved(replayed(res) ? "again" : "saved");
      setEditing(null);
      formEl.reset();
      router.refresh();
    }
  }

  return (
    <div className="mz-stack mz-stack--lg">
      <Card>
        {branches.length === 0 ? (
          <p className="mz-body">{t("empty")}</p>
        ) : (
          <div className="mz-table-wrap">
            <table className="mz-table">
              <thead>
                <tr>
                  <th scope="col">{t("columns.code")}</th>
                  <th scope="col">{t("columns.name")}</th>
                  <th scope="col">{t("columns.phone")}</th>
                  <th scope="col">{t("columns.maxDiscount")}</th>
                  <th scope="col">{t("columns.status")}</th>
                  <th scope="col">
                    <span className="mz-sr">{c("edit")}</span>
                  </th>
                </tr>
              </thead>
              <tbody>
                {branches.map((b) => (
                  <tr key={b.id}>
                    <td>
                      <bdi dir="ltr">{b.code}</bdi>
                    </td>
                    <td>{locale === "en" && b.nameEn ? b.nameEn : b.nameAr}</td>
                    <td>{b.phone ? <bdi dir="ltr">{b.phone}</bdi> : "—"}</td>
                    <td><bdi dir="ltr">{b.maxDiscountPct ? `${b.maxDiscountPct}%` : "0%"}</bdi></td>
                    <td>
                      <StatusBadge tone={b.isActive ? "posted" : "neutral"}>{b.isActive ? s("active") : s("inactive")}</StatusBadge>
                    </td>
                    <td>
                      <Button variant="ghost" onClick={() => { setEditing(b); setSaved(null); }}>
                        {c("edit")}
                      </Button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>

      <Card>
        <form key={editing?.id ?? "new"} onSubmit={onSubmit} className="mz-stack">
          <h2 className="mz-h-feature">{editing ? t("editTitle") : t("newTitle")}</h2>
          {editing ? null : <RecordedBefore answer={once.earlierOf()} />}
          {form.error && (editing || !once.earlierOf()) ? <Banner tone="error">{form.error}</Banner> : null}
          {saved ? <Banner tone="info">{saved === "again" ? te("recorded.before") : t("saved")}</Banner> : null}
          <div className="mz-grid-2">
            <Field label={f("nameAr")} name="nameAr" required maxLength={120} defaultValue={editing?.nameAr} error={form.fields.nameAr} />
            <Field label={f("nameEn")} name="nameEn" maxLength={120} dir="ltr" defaultValue={editing?.nameEn ?? ""} error={form.fields.nameEn} />
            <Field label={f("code")} name="code" required={!editing} maxLength={20} pattern="[A-Za-z0-9_\-]+" dir="ltr" hint={t("codeHint")} defaultValue={editing?.code} error={form.fields.code} />
            <Field label={f("phone")} name="phone" type="tel" maxLength={40} dir="ltr" defaultValue={editing?.phone ?? ""} error={form.fields.phone} />
          </div>
          <div className="mz-grid-2">
            <Field label={f("address")} name="address" maxLength={300} defaultValue={editing?.address ?? ""} error={form.fields.address} />
            <Field label={t("city")} name="city" maxLength={100} hint={t("cityHint")} defaultValue={editing?.city ?? ""} error={form.fields.city} />
          </div>
          <Field label={t("maxDiscount")} name="maxDiscountPct" inputMode="decimal" dir="ltr" maxLength={6} hint={t("maxDiscountHint")}
            defaultValue={editing?.maxDiscountPct ?? ""} error={form.fields.maxDiscountPct} />
          {editing ? (
            <label className="mz-check">
              <input type="checkbox" name="isActive" defaultChecked={editing.isActive} />
              <span>{t("isActive")}</span>
            </label>
          ) : null}
          <div className="mz-row">
            <Button variant="primary" type="submit" disabled={form.pending}>
              {c("save")}
            </Button>
            {editing ? <Button onClick={() => setEditing(null)}>{c("cancel")}</Button> : null}
          </div>
        </form>
      </Card>
    </div>
  );
}
