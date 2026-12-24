// How a phone number is typed or pasted into a search, read as the numbers are stored («+249912345678 0912345678»: customer-keywords.ts). Shared by the till's
// customer search and the in-app pickers. Pure, browser-safe.

/** Characters nobody sees: direction marks and isolates (a number copied from WhatsApp or the contacts carries them), joiners, soft hyphen. */
const HIDDEN = /[\u00ad\u061c\u180e\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]/g;
export const dropHidden = (s: string): string => s.replace(HIDDEN, "");

/**
 * The number in a search whose digits are already Latin and hidden marks gone (foldSearch, searchKey), without spaces, dashes and brackets, in the ways it
 * may be stored: the digits as typed (004 is a part of ...1004), and as a whole number is kept: 00249... is +249..., without the zero people keep after the
 * country's code (+249 0912...). Empty = not a number of three digits or more.
 */
export function numberTerms(folded: string): string[] {
  const typed = folded.replace(/[\s\-\u2010-\u2015\u2212().\/]/g, "");
  const kept = typed.replace(/^00(?=[1-9])/, "+").replace(/^(\+?249)0(?=\d)/, "$1");
  return [...new Set([typed, kept])].filter((n) => /^\+?\d{3,}$/.test(n));
}
