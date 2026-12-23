"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { recordedIn } from "@/lib/actions/recorded-read";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Eyebrow } from "@/components/ui/Eyebrow";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { createCompanyAction } from "../actions";

const ACTIVITIES = ["supermarket", "wholesale", "other"] as const;
const TOTAL = 2;

export function OnboardingWizard() {
  const t = useTranslations("onboarding");
  const f = useTranslations("fields");
  const router = useRouter();
  const form = useActionForm(createCompanyAction);
  const made = recordedIn(form.result) ? form.result ?? null : null;
  // One id per wizard visit: a double click or a retry re-sends the same request, and the RPC answers
  // with the same company (Review Focus 4). The id never changes while the page is open.
  const [requestId] = useState(() => crypto.randomUUID());
  const formRef = useRef<HTMLFormElement>(null);
  const [step, setStep] = useState(1);
  const [done, setDone] = useState(false);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (step < TOTAL) return;
    const data = new FormData(e.currentTarget);
    const rate = String(data.get("usdRate") ?? "").replace(/,/g, "").trim();
    const res = await form.submit({
      requestId,
      name: String(data.get("name")),
      branchName: String(data.get("branchName")),
      activityType: data.get("activityType") as (typeof ACTIVITIES)[number],
      usdRate: rate === "" ? undefined : Number(rate),
      taxEnabled: data.get("taxEnabled") === "on",
    });
    if (res?.ok) {
      setDone(true);
      router.replace(`/${(res.data as { company_id: string }).company_id}`); // branch-free: a company just created
    }
  }

  return (
    <Card>
      <form ref={formRef} onSubmit={onSubmit} className="mz-stack">
        <div>
          <Eyebrow>{t("eyebrow")}</Eyebrow>
          <h1 className="mz-h-page">{t("title")}</h1>
          <p className="mz-body">{t("intro")}</p>
        </div>
        <div className="mz-steps" role="img" aria-label={t("step", { current: step, total: TOTAL })}>
          {[1, 2].map((n) => (
            <span key={n} className={`mz-steps__dot${n <= step ? " is-done" : ""}`} />
          ))}
        </div>
        <RecordedBefore answer={made} open={(id) => `/${id}`} />
        {form.error && !made ? <Banner tone="error">{form.error}</Banner> : null}

        <div className="mz-stack" hidden={step !== 1}>
          <Field label={f("name")} name="name" required maxLength={120} autoComplete="organization" error={form.fields.name} />
          <Field label={f("activityType")} as="select" name="activityType" defaultValue="supermarket" error={form.fields.activityType}>
            {ACTIVITIES.map((a) => (
              <option key={a} value={a}>
                {t(`activity.${a}`)}
              </option>
            ))}
          </Field>
          <Field label={f("branchName")} name="branchName" required maxLength={120} hint={t("branchHint")} error={form.fields.branchName} />
        </div>

        <div className="mz-stack" hidden={step !== 2}>
          <p className="mz-meta">{t("currencyNote")}</p>
          <Field
            label={f("usdRate")}
            name="usdRate"
            inputMode="decimal"
            dir="ltr"
            hint={t("usdRateHint")}
            error={form.fields.usdRate}
          />
          <label className="mz-check">
            <input type="checkbox" name="taxEnabled" />
            <span>{t("taxEnabled")}</span>
          </label>
        </div>

        {step < TOTAL ? (
          <Button
            variant="primary"
            block
            onClick={() => {
              if (formRef.current?.reportValidity()) setStep(step + 1);
            }}
          >
            {t("next")}
          </Button>
        ) : (
          <div className="mz-stack">
            <Button variant="primary" type="submit" block disabled={form.pending || done}>
              {t("submit")}
            </Button>
            <Button variant="ghost" block onClick={() => setStep(1)} disabled={form.pending || done}>
              {t("stepCompany")}
            </Button>
          </div>
        )}
      </form>
    </Card>
  );
}
