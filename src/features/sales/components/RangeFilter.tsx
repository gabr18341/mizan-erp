import { useTranslations } from "next-intl";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DateFilter } from "@/components/ui/DateFilter";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select } from "@/components/ui/inputs";
import { FilterBar } from "@/components/ui/layout";
import type { FilterPeriod } from "@/lib/inventory/reports";

/** A from/to GET filter that keeps the other query values (the report tab, the branch). A side that is not a date is shown again, with its error. */
export function RangeFilter({ action, period, keep, labels, choice }: {
  action: string; period: FilterPeriod; keep: Record<string, string>; labels: { from: string; to: string; apply: string };
  /** one more value to choose (T009: the customers' category, the suppliers' kind) */
  choice?: { label: string; name: string; value: string; options: { value: string; label: string }[] };
}) {
  const t = useTranslations("inventoryReports");
  const side = (k: "from" | "to") => ({ defaultValue: period[k] ?? "", defaultText: period.refused[k], error: period.refused[k] === undefined ? undefined : t("filters.invalid") });
  return (
    <Card>
      <Form key={`${JSON.stringify(period.params)}|${choice?.value ?? ""}`} action={action}>
        {Object.entries(keep).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
        <FilterBar dates>
          <DateFilter label={labels.from} name="from" {...side("from")} />
          <DateFilter label={labels.to} name="to" {...side("to")} />
          {choice ? <Select label={choice.label} name={choice.name} defaultValue={choice.value} options={choice.options} /> : null}
          <Button type="submit">{labels.apply}</Button>
        </FilterBar>
      </Form>
    </Card>
  );
}
