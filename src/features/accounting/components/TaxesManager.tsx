"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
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
import { RadioGroup } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { AccountRow, TaxKind, TaxRow } from "@/types/accounting";
import { upsertTaxAction } from "../actions";
import { accountOptions } from "./account-options";
import { TAX_ACCOUNT_KEY } from "./system-keys";
import { kindLocksRate, rateForKind, TAX_KINDS } from "./tax-kind-model";
import { canCorrectTaxKind } from "./tax-kind-correct-model";
import { TaxKindCorrect } from "./TaxKindCorrect";

/**
 * Taxes (tax_upsert): name, kind (standard / zero-rated / exempt, T006 M1: the two others lock the rate at 0), rate 0..100, inclusive
 * flag and optional accounts (allowed ones only; null = mapping). T007 Task 4 (T7-A2): a standard tax at 0% never corrected offers the one
 * correction of its kind (exempt / zero-rated) to whoever manages the taxes (TaxKindCorrect).
 */
export function TaxesManager({ companyId, taxes, accounts, canManage }: {
  companyId: string; taxes: TaxRow[]; accounts: AccountRow[]; canManage: boolean;
}) {
  const t = useTranslations("accounting.taxes");
  const a = useTranslations("accounting");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const te = useTranslations("errors");
  const locale = useLocale();
  const router = useRouter();
  const once = useCreateOnce();
  const form = useActionForm(upsertTaxAction);
  const [editing, setEditing] = useState<TaxRow | "new" | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [correcting, setCorrecting] = useState<TaxRow | null>(null);
  const current = editing === "new" ? null : editing;
  // the kind and the rate typed for the standard kind live while the dialog is open; open() resets them for each tax
  const [kind, setKind] = useState<TaxKind>("standard");
  const [rate, setRate] = useState("");
  function open(x: TaxRow | "new") {
    setNotice(null);
    setKind(x === "new" ? "standard" : x.kind);
    setRate(x === "new" ? "" : Number(x.rate).toString());
    setEditing(x);
  }
  // tax_upsert: an active SDG leaf, liability for sales tax, asset for purchase tax, never a cash box, and of the system
  // accounts only the default tax account of that side (2131 / 1154).
  const allowed = (type: "liability" | "asset") =>
    accounts.filter((x) => !x.isGroup && x.isActive && x.currency === "SDG" && x.type === type && !x.isCashBox
      && !x.isControl && (x.systemKey === null || x.systemKey === TAX_ACCOUNT_KEY[type]));
  const label = (x: AccountRow) => `${x.code} — ${locale === "en" && x.nameEn ? x.nameEn : x.nameAr}`;
  const byId = new Map(accounts.map((x) => [x.id, x]));

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const d = new FormData(e.currentTarget);
    const input = {
      companyId,
      id: current?.id,
      nameAr: String(d.get("name") ?? ""),
      // a locked rate is sent as 0 whatever the field held (the RPC refuses another rate for these kinds)
      rate: kindLocksRate(kind) ? "0" : String(d.get("rate") ?? ""),
      kind,
      isInclusive: d.get("inclusive") === "on",
      accountOut: String(d.get("accountOut") ?? "") || null,
      accountIn: String(d.get("accountIn") ?? "") || null,
      isActive: current ? d.get("active") === "on" : undefined,
    };
    const res = await form.submit(current ? input : once.send(input));
    if (!current && (once.refused(res) || !res)) router.refresh();
    if (res?.ok) {
      setEditing(null);
      setNotice(replayed(res) ? te("recorded.before") : t("saved"));
      router.refresh();
    }
  }

  return (
    <div className="mz-stack mz-stack--lg">
      {notice ? <Banner tone="info">{notice}</Banner> : null}
      {canManage ? (
        <div className="mz-row">
          <Button variant="primary" onClick={() => open("new")}>{t("add")}</Button>
        </div>
      ) : null}
      <Card>
        {taxes.length === 0 ? (
          <>{/* D9 (nav N3): who adds them, for a member who reads only */}<p className="mz-body">{t("empty")}</p>{canManage ? null : <Text variant="meta">{t("whoAdds")}</Text>}</>
        ) : (
          <div className="mz-table-wrap">
            <table className="mz-table">
              <thead>
                <tr>
                  <th scope="col" className="mz-col-name">{t("name")}</th>
                  <th scope="col">{t("kind")}</th>
                  <th scope="col" className="mz-num">{t("rate")}</th>
                  <th scope="col">{t("inclusive")}</th>
                  <th scope="col" className="mz-hide-sm">{t("accountOut")}</th>
                  <th scope="col" className="mz-hide-sm">{t("accountIn")}</th>
                  <th scope="col">{a("vouchers.status")}</th>
                  {canManage ? <th scope="col"><span className="mz-sr">{c("edit")}</span></th> : null}
                </tr>
              </thead>
              <tbody>
                {taxes.map((x) => (
                  <tr key={x.id}>
                    <td>{x.nameAr}</td>
                    <td>
                      {t(`kinds.${x.kind}`)}
                      {/* fix round 1: an unused corrected tax may be set back to standard by tax_upsert; the mark is then not shown */}
                      {x.kindCorrectedAt && x.kind !== "standard" ? <Text variant="meta">{t("correct.corrected")}</Text> : null}
                    </td>
                    <td className="mz-num"><bdi dir="ltr">{Number(x.rate).toString()}%</bdi></td>
                    <td>{x.isInclusive ? t("yes") : t("no")}</td>
                    <td className="mz-hide-sm">{x.accountOut && byId.get(x.accountOut) ? label(byId.get(x.accountOut)!) : t("defaultAccount")}</td>
                    <td className="mz-hide-sm">{x.accountIn && byId.get(x.accountIn) ? label(byId.get(x.accountIn)!) : t("defaultAccount")}</td>
                    <td><StatusBadge tone={x.isActive ? "posted" : "neutral"}>{a(`status.${x.isActive ? "active" : "inactive"}`)}</StatusBadge></td>
                    {canManage ? (
                      <td>
                        <div className="mz-row">
                          <Button variant="ghost" onClick={() => open(x)}>{c("edit")}<span className="mz-sr"> {x.nameAr}</span></Button>
                          {canCorrectTaxKind(x) ? (
                            <Button variant="ghost" onClick={() => { setNotice(null); setCorrecting(x); }}>
                              {t("correct.open")}<span className="mz-sr"> {x.nameAr}</span>
                            </Button>
                          ) : null}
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
      {/* fix round 1: who manages the taxes (and corrects a kind), for a member who reads only, under a list too */}
      {!canManage && taxes.length > 0 ? <Text variant="meta">{t("whoAdds")}</Text> : null}
      {canManage ? (
        <Dialog open={editing !== null} onClose={() => setEditing(null)} title={current ? t("edit") : t("add")} closeLabel={c("cancel")}>
          <form key={current?.id ?? "new"} onSubmit={onSubmit} className="mz-stack" noValidate>
            {current ? null : <RecordedBefore answer={once.earlierOf()} />}
            {form.error && (current || !once.earlierOf()) ? <Banner tone="error">{form.error}</Banner> : null}
            <Field label={t("name")} name="name" required maxLength={120} defaultValue={current?.nameAr} error={form.fields.nameAr} />
            <RadioGroup legend={t("kind")} name="kind" value={kind} onChange={(v) => setKind(v as TaxKind)}
              options={TAX_KINDS.map((k) => ({ value: k, label: t(`kinds.${k}`) }))} errors={[form.fields.kind]} />
            {/* zero-rated and exempt: the rate is 0 and cannot be typed (readOnly, so it is still read and announced) */}
            <Field label={t("rate")} name="rate" required inputMode="decimal" dir="ltr" value={rateForKind(kind, rate)}
              onChange={(e) => setRate(e.target.value)} readOnly={kindLocksRate(kind)}
              hint={kindLocksRate(kind) ? t("rateLocked") : undefined} error={form.fields.rate} />
            <label className="mz-check">
              <input type="checkbox" name="inclusive" defaultChecked={current?.isInclusive ?? false} />
              <span>{t("inclusive")}</span>
            </label>
            {/* empty = the default tax account: the placeholder says so, and the clear button goes back to it */}
            <SearchSelect label={t("accountOut")} name="accountOut" defaultValue={current?.accountOut ?? ""} error={form.fields.accountOut}
              messages={ui.select} placeholder={t("defaultAccount")} clearable options={accountOptions(allowed("liability"), { locale })} />
            <SearchSelect label={t("accountIn")} name="accountIn" defaultValue={current?.accountIn ?? ""} error={form.fields.accountIn}
              messages={ui.select} placeholder={t("defaultAccount")} clearable options={accountOptions(allowed("asset"), { locale })} />
            {current ? (
              <label className="mz-check">
                <input type="checkbox" name="active" defaultChecked={current.isActive} />
                <span>{t("active")}</span>
              </label>
            ) : null}
            <div className="mz-row">
              <Button variant="primary" type="submit" disabled={form.pending}>{c("save")}</Button>
            </div>
          </form>
        </Dialog>
      ) : null}
      {canManage && correcting ? (
        <TaxKindCorrect key={correcting.id} companyId={companyId} tax={correcting} open onClose={() => setCorrecting(null)}
          onDone={() => { setCorrecting(null); setNotice(t("correct.done")); router.refresh(); }} />
      ) : null}
    </div>
  );
}
