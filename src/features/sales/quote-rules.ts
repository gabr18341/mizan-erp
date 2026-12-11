// When a quote has run out (T004 follow-ups Task 9), apart from the screen so the repository's list rows and the quote screen judge it alike.
// No clock here: "today" is the COMPANY's calendar day, worked out on the server (Review Focus 1: a quote that ends at midnight in Khartoum
// is judged the way sales_quote_to_invoice judges it, never by the browser's or the server's UTC date).

/** valid_until (a date) is before today in the company's zone: the quote no longer converts until its date is extended. */
export function isExpired(validUntil: string | null, todayInCompanyZone: string): boolean {
  return validUntil !== null && validUntil !== "" && validUntil < todayInCompanyZone;
}
