"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { RateInfo } from "@/types/accounting";
import { setExchangeRateAction } from "../actions";
import { fmtDateTime, fmtRate } from "./format-lite";

/**
 * «سعر الدولار اليوم» in the top bar: today's rate, and (with rates.manage) a dialog to enter a new one. The field
 * accepts Arabic digits and separators ("٢٬٦٥٠"); the schema turns them into "2650" before the Action is called.
 */
export function RateWidget({
  companyId,
  rate,
  canEdit,
  open,
  onOpenChange,
}: {
  companyId: string;
  rate: RateInfo | null;
  canEdit: boolean;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const t = useTranslations("rate");
  const locale = useLocale();
  const router = useRouter();
  const form = useActionForm(setExchangeRateAction);
  const [saved, setSaved] = useState(false);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setSaved(false);
    const value = String(new FormData(e.currentTarget).get("rate") ?? "");
    const res = await form.submit({ companyId, currency: "USD", rate: value });
    if (res?.ok) {
      setSaved(true);
      onOpenChange(false);
      router.refresh();
    }
  }

  const value = rate ? fmtRate(rate.rate) : null;
  const label = (
    <>
      <span className="mz-rate__label">{t("short")}</span>
      {value ? (
        <bdi className="mz-amount" dir="ltr" data-testid="usd-rate">
          {value}
        </bdi>
      ) : (
        <span className="mz-rate__label">{t("none")}</span>
      )}
    </>
  );

  return (
    <div className="mz-rate" title={rate ? t("updatedAt", { when: fmtDateTime(rate.effectiveAt, locale) }) : undefined}>
      {canEdit ? (
        <button
          type="button"
          className="mz-btn mz-btn--ghost mz-rate__btn"
          aria-label={value ? `${t("update")}: ${value}` : t("update")}
          onClick={() => {
            setSaved(false);
            onOpenChange(true);
          }}
        >
          {label}
        </button>
      ) : (
        <span className="mz-rate">{label}</span>
      )}
      {saved ? <span className="mz-sr" role="status">{t("saved")}</span> : null}
      {canEdit ? (
        <Dialog open={open} onClose={() => onOpenChange(false)} title={t("label")} closeLabel={t("close")}>
          <form onSubmit={onSubmit} className="mz-stack" noValidate>
            {form.error ? <Banner tone="error">{form.error}</Banner> : null}
            {rate ? (
              <p className="mz-meta">{t("updatedAt", { when: fmtDateTime(rate.effectiveAt, locale) })}</p>
            ) : null}
            <Field
              label={t("field")}
              name="rate"
              inputMode="decimal"
              dir="ltr"
              autoComplete="off"
              required
              hint={t("hint")}
              error={form.fields.rate}
            />
            <div className="mz-row">
              <Button variant="primary" type="submit" disabled={form.pending}>
                {t("submit")}
              </Button>
            </div>
          </form>
        </Dialog>
      ) : null}
    </div>
  );
}
