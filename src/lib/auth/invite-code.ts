// What this tab remembers of a code it asked for on the invitation page (T010): for whom and under what name, so that a page the phone reloaded shows
// the code's field again. sessionStorage, for the hour a code lives. Never the invitation's token (it stays in the page's own address) and never the
// password. And the invited e-mail, carried once to «forgot your password» so that he does not type it.

export const CODE_KEY = "mizan:invite-code";
export const FORGOT_KEY = "mizan:forgot-email";
const HOUR = 3600_000;

/** `before`: no e-mail was sent for this request, one had gone to the address less than a minute earlier. */
export type CodeSent = { email: string; name: string; at: number; before: boolean };
const same = (a: string, b: string) => a.trim().toLowerCase() === b.trim().toLowerCase();

export function parseCodeSent(raw: string | null, email: string, now: number): CodeSent | null {
  if (!raw) return null;
  try {
    const v = JSON.parse(raw) as Partial<CodeSent> | null;
    if (!v || typeof v.email !== "string" || typeof v.name !== "string" || typeof v.at !== "number") return null;
    return same(v.email, email) && v.at <= now + 60_000 && now - v.at < HOUR ? { email: v.email, name: v.name, at: v.at, before: v.before === true } : null;
  } catch {
    return null;
  }
}

/** Storage that is blocked or full keeps nothing: the page then starts from the name again. */
const quietly = <T>(run: () => T): T | null => { try { return run(); } catch { return null; } };

export const readCodeSent = (email: string, now: number = Date.now()): CodeSent | null => quietly(() => parseCodeSent(sessionStorage.getItem(CODE_KEY), email, now));
export const writeCodeSent = (email: string, name: string, before: boolean, now: number = Date.now()): void => void quietly(() => sessionStorage.setItem(CODE_KEY, JSON.stringify({ email, name, before, at: now })));
export const dropCodeSent = (): void => void quietly(() => sessionStorage.removeItem(CODE_KEY));

export const carryForgotEmail = (email: string): void => void quietly(() => sessionStorage.setItem(FORGOT_KEY, email));
export const carriedForgotEmail = (): string => quietly(() => sessionStorage.getItem(FORGOT_KEY)) ?? "";
export const dropForgotEmail = (): void => void quietly(() => sessionStorage.removeItem(FORGOT_KEY));
