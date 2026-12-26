/**
 * Texts that stay on the server, so they are in no page's client payload (every page carries the rest of the catalogue): sentences only a
 * member with a permission may see (`inventoryCost`, read there and passed as props), and the words of screens drawn by server components
 * alone. Not `settings.audit`: the side menu and the page trail draw its title in the browser.
 * src/i18n/__tests__/server-only.test.ts reads the client files and fails when one of them asks for a text of this list.
 */
export const SERVER_ONLY = [
  "inventoryCost", "inventoryReports", "share", "dashboard", "exports", "sales.reports", "purchases.payables", "hr.reports", "printDoc", "auditLog",
] as const;

type Tree = { [key: string]: unknown };

/** The catalogue a page sends to the browser. */
export const pageMessages = <T extends Tree>(all: T): T => withoutPaths(all, SERVER_ONLY) as T;

/** The catalogue without the given paths; what is given is not changed (it is shared by every request). */
export function withoutPaths(tree: Tree, paths: readonly string[]): Tree {
  const out: Tree = {};
  for (const [key, value] of Object.entries(tree)) {
    if (paths.includes(key)) continue;
    const under = paths.filter((p) => p.startsWith(`${key}.`)).map((p) => p.slice(key.length + 1));
    out[key] = under.length ? withoutPaths(value as Tree, under) : value;
  }
  return out;
}
