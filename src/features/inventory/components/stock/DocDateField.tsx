"use client";

import { useTranslations } from "next-intl";
import { DateInput } from "@/components/ui/DateInput";
import { todayIso } from "@/lib/date/dates";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { isPastDay } from "./doc-date";
import { COMPANY_TZ } from "./stock-format";

/** The company's calendar day now (never the UTC day): the newest date a stock document may carry. */
export const useCompanyToday = (): string => todayIso(COMPANY_TZ);

/**
 * The document date of a stock document (O32), the shared date field with the project's entry rules: it fills itself with today, takes
 * no day after today (and none before `min`: a receipt is never dated before its send), and says in one line what a past date means
 * (the posting uses today's stock and value). `error` is the database's sentence for the field. Counts and opening stock have none.
 */
export function DocDateField({ label, value, onChange, error, disabled, min, hint }: {
  label: string; value: string; onChange: (value: string) => void; error?: string; disabled?: boolean;
  /** ISO: the receipt's send date. */
  min?: string;
  /** Shown while the date is not in the past (the receive dialog: «not before the send date»). */
  hint?: string;
}) {
  const tc = useTranslations("inventory.stock.common");
  const ui = useUiMessages();
  const today = useCompanyToday();
  return (
    <DateInput label={label} value={value} onChange={onChange} messages={ui.date} defaultToday={COMPANY_TZ} required min={min} max={today} disabled={disabled}
      error={error} hint={isPastDay(value, today) ? tc("docDatePast") : hint} />
  );
}
