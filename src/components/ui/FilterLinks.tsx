import NextLink from "next/link";

/**
 * One filter of a list as links with their counts (all, active, ended…): the choice lives in the address, so it works without script and can be
 * shared. The current one is filled and `aria-current`, never colour alone; they wrap on a phone.
 */
export function FilterLinks({ label, items, active }: { label: string; items: { id: string; label: string; href: string; count?: number }[]; active: string }) {
  return (
    <nav className="mz-filterlinks" aria-label={label}>
      {items.map((x) => (
        <NextLink key={x.id} className="mz-filterlinks__link" href={x.href} aria-current={x.id === active ? "true" : undefined} scroll={false}>
          {x.label}
          {x.count !== undefined ? <span className="mz-filterlinks__count">{x.count}</span> : null}
        </NextLink>
      ))}
    </nav>
  );
}
