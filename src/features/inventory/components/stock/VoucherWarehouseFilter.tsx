"use client";

import { useRouter } from "next/navigation";
import { Select } from "@/components/ui/inputs";
import { hrefWithBranch } from "@/lib/branch/current-branch";

/** The list's warehouse filter (stock_voucher_list takes warehouse_id): picking one reloads the list with ?warehouse=, keeping the tab and the current branch. */
export function VoucherWarehouseFilter({ label, allLabel, companyId, path, tab, branch, value, options }: {
  label: string; allLabel: string; companyId: string; path: string; tab: string; branch: string | null; value: string; options: { value: string; label: string }[];
}) {
  const router = useRouter();
  return (
    <Select label={label} value={value} options={[{ value: "", label: allLabel }, ...options]}
      onChange={(e) => router.push(hrefWithBranch(`/${companyId}/inventory/${path}?tab=${tab}${e.target.value ? `&warehouse=${e.target.value}` : ""}`, branch))} />
  );
}
