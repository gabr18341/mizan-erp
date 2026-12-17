// The last sale shared on WhatsApp (feat/pos-cashier-ux, H5): a wa.me link only (no API, nothing sent by the till). With the customer's
// phone the chat with them opens; without one WhatsApp asks whom to send it to.

/**
 * A phone as wa.me wants it: digits only, with the country code. A Sudanese local number (0912345678) gets 249; 00 and + prefixes are
 * dropped. null = nothing that looks like a phone number (WhatsApp then asks for the contact).
 */
export function waPhone(raw: string | null | undefined, countryCode = "249"): string | null {
  if (!raw) return null;
  const ascii = raw.replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x660)).replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x6f0));
  let digits = ascii.replace(/[^0-9+]/g, "");
  if (digits.startsWith("+")) digits = digits.slice(1);
  else if (digits.startsWith("00")) digits = digits.slice(2);
  else if (digits.startsWith("0")) digits = countryCode + digits.slice(1);
  digits = digits.replace(/\D/g, "");
  return digits.length >= 8 && digits.length <= 15 ? digits : null;
}

/** The wa.me link with the message filled in. */
export function whatsappHref(phone: string | null | undefined, text: string): string {
  const to = waPhone(phone);
  return `https://wa.me/${to ?? ""}?text=${encodeURIComponent(text)}`;
}
