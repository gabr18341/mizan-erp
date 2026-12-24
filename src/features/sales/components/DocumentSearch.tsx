import { getTranslations } from "next-intl/server";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { HiddenInput, TextInput } from "@/components/ui/inputs";
import { FilterBar } from "@/components/ui/layout";

/** The search of the invoices and the quotes lists (T009): a part of the customer's order number, or the document's number. `keep`: the tab and the branch. */
export async function DocumentSearch({ action, q, keep }: { action: string; q: string; keep: Record<string, string | null | undefined> }) {
  const t = await getTranslations("sales.docSearch");
  return (
    <Card>
      <Form key={q} action={action}>
        {Object.entries(keep).map(([k, v]) => (v ? <HiddenInput key={k} name={k} value={v} /> : null))}
        <FilterBar>
          <TextInput label={t("label")} hint={t("hint")} name="q" type="search" defaultValue={q} autoComplete="off" dir="auto" maxLength={60} />
          <Button type="submit">{t("apply")}</Button>
        </FilterBar>
      </Form>
    </Card>
  );
}
