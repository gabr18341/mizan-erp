"use client";

import { useParams, usePathname } from "next/navigation";
import { Icon } from "./Icon";

/**
 * The browser part of the 404 screen: the address that was not found (left-to-right, useful when reporting a broken link), home and
 * back. Home is the current company when the address has one, otherwise "/" (which routes to login, onboarding or the first company).
 * Back returns in history, or goes home when the page was opened directly (nothing to go back to).
 * Deliberately a plain <a> and <button> with the button classes, not Button / next/link: this file ships with the not-found boundary
 * of every company page, and next/link + Button + LinkPending + Spinner cost ~4 KB gzipped there (bundle-size budget). Leaving a
 * 404 with a full page load is fine.
 */
export function NotFoundActions({ pathLabel, home, back }: { pathLabel: string; home: string; back: string }) {
  const pathname = usePathname();
  const params = useParams<{ companyId?: string }>();
  // branch-free: a 404 leaves the page whole (and this file stays free of the shared modules, see above)
  const homeHref = params?.companyId ? `/${params.companyId}` : "/";
  return (
    <>
      {pathname ? (
        <p className="mz-notfound__path">
          <span>{pathLabel}</span>
          <code dir="ltr">{pathname}</code>
        </p>
      ) : null}
      <div className="mz-notfound__actions">
        <a className="mz-btn mz-btn--primary" href={homeHref}>
          <Icon name="home" size="sm" />
          {home}
        </a>
        <button
          type="button"
          className="mz-btn mz-btn--ghost"
          onClick={() => (window.history.length > 1 ? window.history.back() : window.location.assign(homeHref))}
        >
          {back}
        </button>
      </div>
    </>
  );
}
