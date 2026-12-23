// The till's customer search, on the device's own copy (nav: the customer dialog and «آجل» in the pay dialog). Pure.
import { customerKeywords } from "@/lib/search/customer-keywords";
import type { ServerCustomer } from "./types";

type Searched = Pick<ServerCustomer, "name" | "code" | "phone" | "whatsapp" | "is_active" | "is_cash_customer">;

/** A customer the search shows: an active, named one, by a part of his name, of his phone or WhatsApp number, or by his whole code. */
export function customerMatches(c: Searched, term: string): boolean {
  return c.is_active && !c.is_cash_customer && (!term || c.name.includes(term) || customerKeywords(c).includes(term) || (c.code ?? "") === term);
}
