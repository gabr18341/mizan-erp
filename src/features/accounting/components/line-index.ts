// Server line/row errors index the lines that were SENT (blank lines are dropped before sending), not the lines on screen.
// These helpers remember, at submit time, which on-screen line each sent line came from, and map an error back to it.

/** The keys of the lines that are sent, in sending order. */
export function sentKeys<T, K>(items: readonly T[], isSent: (item: T) => boolean, keyOf: (item: T) => K): K[] {
  return items.filter(isSent).map(keyOf);
}

/**
 * The on-screen key of a sent line. `base` 1 for the RPCs' {line: n} / {row: n}, 0 for zod paths ("lines.0.debit").
 * undefined when the index is outside what was sent.
 */
export function keyOfSent<K>(keys: readonly K[], index: number, base: 0 | 1): K | undefined {
  const i = index - base;
  return Number.isInteger(i) && i >= 0 && i < keys.length ? keys[i] : undefined;
}

/**
 * Re-keys field messages ({"line.3.accountId": msg} from the server, {"lines.2.debit": msg} from zod) by on-screen key:
 * {"<key>.<field>": msg}. Messages that are not about a line are dropped.
 */
export function errorsByKey<K extends string | number>(
  fields: Record<string, string>,
  keys: readonly K[],
  prefixes: { server: string; client: string },
): Record<string, string> {
  const out: Record<string, string> = {};
  for (const [name, msg] of Object.entries(fields)) {
    const parts = name.split(".");
    if (parts.length < 3) continue;
    const [prefix, idx, ...rest] = parts;
    const base = prefix === prefixes.server ? 1 : prefix === prefixes.client ? 0 : null;
    if (base === null) continue;
    const key = keyOfSent(keys, Number(idx), base);
    if (key !== undefined) out[`${key}.${rest.join(".")}`] = msg;
  }
  return out;
}
