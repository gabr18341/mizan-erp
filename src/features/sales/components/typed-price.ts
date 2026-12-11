import { parseAmountInput } from "@/lib/money/parse";

// Its own module, not sale-lines-model: the sale form loads that one with the page and never types a price (bundle budget of sales/new).
/**
 * A price typed on a line (a quote, by a holder of pos.price.override; Task 7 review): the money rule of a unit price, the server's
 * numeric(20,4) and sales_doc_lines' pattern: a number (Arabic digits and separators accepted), not negative, at most 4 decimals and 12
 * whole digits; a field emptied by the user is a problem too. null = acceptable (or no price at all: the list's own "noPrice");
 * "price" = the line's problem key (lineProblem.price).
 */
export function typedPriceProblem(text: string | null | undefined): "price" | null {
  if (text === null || text === undefined) return null;
  const v = parseAmountInput(text);
  if (v === null || v.startsWith("-")) return "price";
  const [whole, frac = ""] = v.split(".");
  return frac.length > 4 || whole.replace(/^0+(?=\d)/, "").length > 12 ? "price" : null;
}
