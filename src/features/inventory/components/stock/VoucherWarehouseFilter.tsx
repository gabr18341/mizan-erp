"use client";

import { useRouter } from "next/navigation";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { hrefWithBranch } from "@/lib/branch/current-branch";

/** The list's warehouse filter (stock_voucher_list takes warehouse_id): picking one reloads the list with ?warehouse=, keeping the tab and the current branch. */
export function VoucherWarehouseFilter({ label, allLabel, companyId, path, tab, branch, value, options }: {
  label: string; allLabel: string; companyId: string; path: string; tab: string; branch: string | null; value: string; options: { value: string; label: string }[];
}) {
  const router = useRouter();
  const ui = useUiMessages();
  // «all warehouses» is the empty choice: the placeholder says it and the clear button goes back to it. An unknown ?warehouse= keeps its
  // value (the list is filtered by it) while the field shows the placeholder.
  return (
    <SearchSelect label={label} messages={ui.select} value={value} options={options} placeholder={allLabel} clearable
      onChange={(v) => router.push(hrefWithBranch(`/${companyId}/inventory/${path}?tab=${tab}${v ? `&warehouse=${v}` : ""}`, branch))} />
  );
}
