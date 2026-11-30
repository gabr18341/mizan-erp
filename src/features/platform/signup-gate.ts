/**
 * Sign-up is closed until launch: the page shows a notice and sends people to WhatsApp to book.
 * Open it by setting NEXT_PUBLIC_SIGNUP_OPEN=1 on the Vercel project (the value is read at build time).
 */
export const signupOpen = process.env.NEXT_PUBLIC_SIGNUP_OPEN === "1";

/** Sales WhatsApp number, same default as the landing page (international form; non-digits are ignored). */
const WHATSAPP = process.env.NEXT_PUBLIC_WHATSAPP_NUMBER ?? "966565950609";

export function bookingUrl(text: string, number: string = WHATSAPP): string {
  return `https://wa.me/${number.replace(/\D/g, "")}?text=${encodeURIComponent(text)}`;
}
