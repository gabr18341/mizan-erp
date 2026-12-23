import NextLink from "next/link";

export type TabItem = { id: string; label: string; href: string; count?: number | string };

/**
 * Views of one list or document (transfers sent / received, counts open / done) as links: the view lives in the URL, so it works
 * before JavaScript loads and the server reads it. The current one is `aria-current="page"` and underlined (never colour alone).
 * Server-safe; scrolls sideways on a narrow phone instead of wrapping.
 */
export function Tabs({ label, items, active }: { label: string; items: TabItem[]; active: string }) {
  return (
    <nav className="mz-tabs mz-no-print" aria-label={label}>
      {items.map((t) => {
        const on = t.id === active;
        return (
          <NextLink key={t.id} className={on ? "mz-tabs__tab is-active" : "mz-tabs__tab"} href={t.href} aria-current={on ? "page" : undefined}>
            {t.label}
            {t.count !== undefined ? <span className="mz-tabs__count">{t.count}</span> : null}
          </NextLink>
        );
      })}
    </nav>
  );
}
