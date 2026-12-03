"use client";

import { useState } from "react";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { DateInput } from "./DateInput";

/**
 * A date of a GET filter form (reports). It starts from the URL's value (`defaultValue`, ISO, "" for none) and keeps its own state; the
 * visible field is submitted under `name` as typed (day/month/year), so the form works before JavaScript loads and the URL keeps the
 * filter. The server reads the text (filterDate in @/lib/inventory/reports accepts ISO and day/month/year, Arabic digits too).
 */
export function DateFilter({ label, name, defaultValue, defaultText, hint, error, min, max }: {
  label: string; name: string; defaultValue: string;
  /** the text the server refused (not a date): shown again in the field, with `error`, instead of an empty field */
  defaultText?: string;
  hint?: string; error?: string; min?: string; max?: string;
}) {
  const ui = useUiMessages();
  const [value, setValue] = useState(defaultValue);
  return <DateInput label={label} value={value} onChange={setValue} messages={ui.date} hint={hint} error={error} min={min} max={max} textName={name} initialText={defaultText} />;
}
