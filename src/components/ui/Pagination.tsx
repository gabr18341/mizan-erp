import { Link } from "./Link";
import { Row } from "./layout";

/** Keyset paging: back to the first page (shown after the first) and on to the next. Pass null to hide a link. */
export function Pagination({ firstHref, nextHref, firstLabel, nextLabel, label }: { firstHref: string | null; nextHref: string | null; firstLabel: string; nextLabel: string; /** Accessible name of the navigation ("pages"); recommended. */ label?: string }) {
  if (!firstHref && !nextHref) return null;
  const links = (
    <Row>
      {firstHref ? <Link tap href={firstHref}>{firstLabel}</Link> : null}
      {nextHref ? <Link tap href={nextHref}>{nextLabel}</Link> : null}
    </Row>
  );
  return label ? <nav aria-label={label}>{links}</nav> : links;
}
