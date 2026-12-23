// The options of a customer picker (SearchSelect): the name as the label, the customer code as the searchable code, his numbers and
// his English name as hidden keywords (a cashier often knows the number, not the spelling). Pure, so it is tested without a browser.
import type { SelectOption } from "@/components/ui/search-select-model";
import { customerKeywords } from "@/lib/search/customer-keywords";
import type { CustomerRow } from "@/types/sales";

type Customer = Pick<CustomerRow, "id" | "code" | "name" | "isCash"> & Partial<Pick<CustomerRow, "phone" | "phone2" | "whatsapp" | "nameEn" | "currency">>;

export function customerOptions(customers: readonly Customer[], opts: {
  /** The cash customer's name on this screen («عميل نقدي»). */
  cashLabel: string;
  /** Marks one customer that is no longer active (an old quote's customer): added after the name. */
  stopped?: { id: string | null | undefined; tag: string };
}): SelectOption[] {
  return customers.map((c) => {
    if (c.isCash) return { value: c.id, label: opts.cashLabel, keywords: c.name };
    const usd = c.currency === "USD" ? " · USD" : "";
    const stopped = opts.stopped?.id && c.id === opts.stopped.id ? ` — ${opts.stopped.tag}` : "";
    const option: SelectOption = { value: c.id, label: `${c.name}${usd}${stopped}`, hint: c.code };
    const words = customerKeywords(c);
    if (words) option.keywords = words;
    return option;
  });
}
