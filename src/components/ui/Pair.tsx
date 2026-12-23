import type { ReactNode } from "react";

/**
 * Two values beside a pair of words («فواتير / مدفوعات»): each is a left-to-right run of its own and the slash stands outside both, so in Arabic
 * the first is read first, on the right, as its word is. Both in ONE left-to-right run stand under each other's word. It takes the page's
 * direction even in a numeric cell, which is left to right.
 */
export function Pair({ first, second }: { first: ReactNode; second: ReactNode }) {
  return <span className="mz-pair"><bdi dir="ltr">{first}</bdi> / <bdi dir="ltr">{second}</bdi></span>;
}
