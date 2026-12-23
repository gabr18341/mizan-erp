// The till's customer search, on the device's own copy (nav: the customer dialog and «آجل» in the pay dialog). Pure.
import { customerKeywords } from "@/lib/search/customer-keywords";
import { numberTerm } from "@/lib/search/number-term";
import { searchKey } from "./catalog";
import type { ServerCustomer } from "./types";

type Searched = Pick<ServerCustomer, "name" | "code" | "phone" | "phone2" | "whatsapp" | "name_en" | "is_active" | "is_cash_customer">;

/**
 * A customer the search shows: an active, named one, by his whole code, or by every word typed being a part of his names or numbers (letters and digits
 * read as the in-app pickers read them: searchKey), or by a number typed or pasted any way (numberTerm). An older cache has fewer of his numbers.
 */
export function customerMatches(c: Searched, term: string): boolean {
  if (!c.is_active || c.is_cash_customer) return false;
  const q = searchKey(term);
  if (!q || searchKey(c.code ?? "") === q) return true;
  const words = searchKey(customerKeywords({ phone: c.phone, phone2: c.phone2, whatsapp: c.whatsapp, nameEn: c.name_en }));
  const hay = `${searchKey(c.name)} ${words}`;
  if (q.split(" ").every((w) => hay.includes(w))) return true;
  const number = numberTerm(q);
  return number !== null && words.includes(number);
}
