// The code of an e-mail (T010), as people really type and paste it. The authenticator's code has its own rule (two-step.ts normalizeCode: six digits).

/** What the hosted project is set to send, and what the texts say. A project set otherwise (6 to 10, Supabase's own bounds) still works. */
export const EMAIL_CODE_DIGITS = 8;

const ASCII = (s: string) => s.replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660)).replace(/[\u06f0-\u06f9]/g, (d) => String(d.charCodeAt(0) - 0x06f0));

/**
 * 6 to 10 digits: Arabic-Indic and Persian ones become ASCII; spaces, dashes and invisible direction marks go. Out of a pasted sentence the one run that can be
 * a code is taken; two different ones are a guess, so none is.
 */
export function emailCode(raw: string): string | null {
  const text = ASCII(raw).replace(/[\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]/g, "");
  const bare = text.replace(/[\s\-\u2010-\u2015\u2212.]/g, "");
  if (/^\d{6,10}$/.test(bare)) return bare;
  if (/^\d*$/.test(bare)) return null;
  const only = (found: string[]) => { const all = new Set(found); return all.size === 1 ? [...all][0] : null; };
  const runs = text.match(/(?<!\d)\d{6,10}(?!\d)/g) ?? [];
  if (runs.length > 0) return only(runs);
  // «4829 1357» inside a sentence
  return only((text.match(/(?<!\d)\d{3,5}[ \-]\d{3,5}(?!\d)/g) ?? []).map((g) => g.replace(/\D/g, "")));
}
