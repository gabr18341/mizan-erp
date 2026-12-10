// A page opened by a fix link that moves on after its action (a new voucher or count → its own page) keeps the `return` of its query,
// so the way back is still offered there (nav N3 review I-3). Tiny and dependency-free: the stock editors carry it. The target page
// validates it (safeReturnPath) before showing it.
export function carryReturn(href: string, search: string): string {
  const back = new URLSearchParams(search).get("return");
  return back ? `${href}${href.includes("?") ? "&" : "?"}return=${encodeURIComponent(back)}` : href;
}
