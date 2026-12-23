import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DateFilter } from "@/components/ui/DateFilter";
import { Form } from "@/components/ui/Form";
import { HiddenInput, Select } from "@/components/ui/inputs";
import { FilterBar } from "@/components/ui/layout";

/** A from/to GET filter that keeps the other query values (the report tab, the branch). */
export function RangeFilter({ action, from, to, keep, labels, choice }: {
  action: string; from: string; to: string; keep: Record<string, string>; labels: { from: string; to: string; apply: string };
  /** one more value to choose (T009: the customers' category, the suppliers' kind) */
  choice?: { label: string; name: string; value: string; options: { value: string; label: string }[] };
}) {
  return (
    <Card>
      <Form key={`${from}|${to}|${choice?.value ?? ""}`} action={action}>
        {Object.entries(keep).map(([k, v]) => <HiddenInput key={k} name={k} value={v} />)}
        <FilterBar>
          <DateFilter label={labels.from} name="from" defaultValue={from} />
          <DateFilter label={labels.to} name="to" defaultValue={to} />
          {choice ? <Select label={choice.label} name={choice.name} defaultValue={choice.value} options={choice.options} /> : null}
          <Button type="submit">{labels.apply}</Button>
        </FilterBar>
      </Form>
    </Card>
  );
}
