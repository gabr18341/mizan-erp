"use client";

import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { SearchSelect } from "./SearchSelect";
import type { SearchSelectProps } from "./SearchSelect";

/**
 * SearchSelect for a server-rendered form (a report's GET filter): it fetches its own sentences, so a Server Component passes only
 * plain data (label, name, defaultValue, options). The choice is sent under `name` by the hidden input, before JavaScript loads too;
 * a value from the URL that is not among the options stays in the hidden input while the field shows the placeholder.
 */
export function SearchSelectField(props: Omit<SearchSelectProps, "messages" | "value" | "onChange" | "open">) {
  const ui = useUiMessages();
  return <SearchSelect {...props} messages={ui.select} />;
}
