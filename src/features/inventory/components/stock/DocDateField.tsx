"use client";

import { useTranslations } from "next-intl";
import { useEffect, useRef } from "react";
import { DateInput } from "@/components/ui/DateInput";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { followCompanyDay, isPastDay } from "./doc-date";

/**
 * The document date of a stock document (O32), the shared date field with the project's entry rules. `today` is the company's day as
 * the SERVER computed it for this render (companies.timezone): the field fills itself with it, takes no day after it (and none before
 * `min`: a receipt is never dated before its send), and says in one line what a past date means (the posting uses today's stock and
 * value). The device's clock is never read. `error` is the database's sentence for the field. Counts and opening stock have none.
 */
export function DocDateField({ label, value, onChange, today, error, disabled, min, hint }: {
  label: string; value: string; onChange: (value: string) => void; today: string; error?: string; disabled?: boolean;
  /** ISO: the receipt's send date. */
  min?: string;
  /** Always shown while there is no error (the receive dialog: «not before the send date»), beside the past-date hint. */
  hint?: string;
}) {
  const tc = useTranslations("inventory.stock.common");
  const ui = useUiMessages();
  // once, when the field is first shown: an empty date becomes the company's today (a person who clears it afterwards means it)
  useEffect(() => {
    if (value === "") onChange(today);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  const past = isPastDay(value, today) ? tc("docDatePast") : undefined;
  return (
    <DateInput label={label} value={value} onChange={onChange} messages={ui.date} required min={min} max={today} disabled={disabled}
      error={error} hint={[past, hint].filter(Boolean).join(" ") || undefined} />
  );
}

/**
 * The editor's side of «the field holds the day it filled itself with»: returns the function to call with every change of the date
 * (previous value, new value). While the value is only the filled-in day, a new company day (a re-read after midnight) moves it on.
 */
export function useDefaultDay(today: string, value: string, set: (value: string) => void) {
  const filled = useRef<string | null>(null);
  useEffect(() => {
    const next = followCompanyDay(value, filled.current, today);
    filled.current = next.filledOn;
    if (next.docDate !== value) set(next.docDate);
    // only a new company day matters here
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [today]);
  return (previous: string, next: string) => { filled.current = previous === "" && next === today ? today : null; };
}
