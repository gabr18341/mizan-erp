"use client";

import { leaveByDocument } from "@/lib/actions/two-step";
import Link from "next/link";
import { useLocale, useTranslations } from "next-intl";
import { usePathname, useRouter, useSearchParams } from "next/navigation";
import { Suspense, lazy, useEffect, useId, useLayoutEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import type { ReactNode } from "react";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { AudienceProvider } from "@/lib/hooks/useAudience";
import { RATE_DIALOG_EVENT } from "@/lib/nav/rate-dialog";
import type { ShellData } from "@/types/platform";
import type { RateInfo } from "@/types/accounting";
import { dropSales } from "@/features/sales/components/sale-stash-drop";
import { checkTillSession, forgetTillSession } from "@/lib/pos/till-session";
import { RateWidget } from "@/features/accounting/components/RateWidget";
import { fmtRate } from "@/features/accounting/components/format-lite";
import { LocaleToggle } from "./LocaleToggle";
import { Banner } from "./ui/Banner";
import { FixScope } from "@/lib/nav/fix-scope";
import { enter, forget } from "./ui/notify-store";
import { Icon } from "./ui/Icon";
import { PageTrail } from "./ui/PageTrail";
import { SideMenu } from "./ui/SideMenu";
import { TimedBanner } from "./ui/TimedBanner";
import { hrefWithBranch, shellBranch, switchBranch } from "@/lib/branch/current-branch";
import { navAreas } from "@/lib/nav/sections";
import { MENU_FOLD_COOKIE, isKeyB } from "@/lib/nav/menu-fold";
import { Dialog } from "./ui/Dialog";
import { AlertsBell, useAlertItems } from "@/features/alerts/components/AlertsBell";
import { subscriptionDaysLeft } from "@/features/alerts/alerts-model";

// the alerts bell's panel (T7-D): its code is fetched when the bell is first hovered, focused or opened, never with the page. A failed fetch
// shows one line in the dialog (never the error page); the next page load tries again.
const loadAlertsPanel = () =>
  import("@/features/alerts/components/AlertsPanel").then((m) => ({ default: m.AlertsPanel }), () => ({ default: AlertsPanelFailed }));
const AlertsPanel = lazy(loadAlertsPanel);
function AlertsPanelFailed() {
  const t = useTranslations("alerts");
  return <p className="mz-meta">{t("loadFailed")}</p>;
}

// the platform never changes while the page is open: nothing to subscribe to
const noSubscribe = () => () => {};

/**
 * Desktop (from 1024px): the side menu on the start side (right in Arabic) holds the logo, the areas with their sections, the language and
 * sign-out; a bar above the page holds where you are and what needs you: the company and branch, today's dollar rate and the alerts bell
 * (feat/topbar-context). Phone: a slim bar with a menu button, the bell and the rate opens the menu as a drawer over the page, the company
 * and branch inside it (no bottom bar: the areas no longer fit in one).
 * `can.*` only decides which links appear; every action is authorized again by the RPCs.
 */
// fetched when «اخرج» is pressed
const SignOutDialog = lazyRetry(() => import("./SignOutDialog").then((m) => m.SignOutDialog));

export function AppShell({
  data,
  rate = null,
  logos,
  folded: foldedAtLoad = false,
  children,
}: {
  data: ShellData;
  /** The logo of the phone bar and of the side menu, rendered on the server (shellLogos): its SVG stays out of the page's JavaScript. */
  logos: { top: ReactNode; side: ReactNode };
  /** Latest USD rate (null: none entered yet). */
  rate?: RateInfo | null;
  /** The desktop menu starts folded to its icons (the person's last choice, read by the server from the MENU_FOLD_COOKIE). */
  folded?: boolean;
  children: ReactNode;
}) {
  const t = useTranslations();
  const locale = useLocale();
  const router = useRouter();
  const [leaving, setLeaving] = useState(false);
  const [rateOpen, setRateOpen] = useState(false);
  // a screen's «أدخل سعر الدولار اليوم» (nav round N1) opens the shell's own rate dialog
  const canRates = data.can.rates;
  useEffect(() => {
    if (!canRates) return;
    const open = () => setRateOpen(true);
    window.addEventListener(RATE_DIALOG_EVENT, open);
    return () => window.removeEventListener(RATE_DIALOG_EVENT, open);
  }, [canRates]);
  // The current branch (R42) lives in ?branch= so server pages can read it; no parameter = the same default as before.
  const pathname = usePathname();
  const search = useSearchParams();
  // one rule with the inventory reports (shellBranch): no parameter is the company, all of a limited member's branches, or his one branch
  const scope = shellBranch(search, data);
  const branchId = scope.shown;
  const setBranchId = (id: string) => {
    const next = switchBranch(search.toString(), id === "all" ? null : id);
    router.replace(next ? `${pathname}?${next}` : pathname, { scroll: false });
  };
  const { company } = data;
  const switchCompany = (id: string) => router.push(`/${id}`); // branch-free: another company has its own branches
  // the same options in the top bar (desktop) and the drawer (phone)
  const companyOptions = data.companies.map((c) => <option key={c.id} value={c.id}>{c.name}</option>);
  const branchLabel = (b: ShellData["branches"][number]) => (locale === "en" && b.nameEn ? b.nameEn : b.nameAr);
  const allLabel = scope.allOption === "company" ? t("shell.allBranches") : t("shell.allMyBranches");
  const branchOptions = (
    <>
      {scope.allOption ? <option value="all">{allLabel}</option> : null}
      {data.branches.map((b) => <option key={b.id} value={b.id}>{branchLabel(b)}</option>)}
    </>
  );
  // the whole name on hover: a long one is cut short in the bar
  const shownBranch = data.branches.find((b) => b.id === branchId);
  const branchName = shownBranch ? branchLabel(shownBranch) : allLabel;
  const home = hrefWithBranch(`/${company.id}`, scope.current);
  // the sales kept for a round trip belong to the company open in this tab: another company's are forgotten (review N3 I-1)
  useEffect(() => dropSales(window.sessionStorage, company.id), [company.id]);
  // the till's offline trust (nav N4b round 1, D3): a marker of another account than the one signed in here is stale
  const userId = data.userId;
  useEffect(() => checkTillSession(window.localStorage, userId), [userId]);
  // the notes belong to this member in this company: another's are never shown (T014-2)
  // before the pages' own effects: a note raised while the new company's page opens is not taken for the old one's
  useLayoutEffect(() => enter(`${userId}:${company.id}`), [userId, company.id]);
  // the desktop bar is sticky: the root keeps its height free at the top of a scroll (app.css). Taken off when this shell is hidden or left
  // (a page kept by cacheComponents stays in the DOM), so no other screen keeps that room
  useLayoutEffect(() => {
    document.documentElement.classList.add("mz-topbar-page");
    return () => document.documentElement.classList.remove("mz-topbar-page");
  }, []);
  // the fix actions of the pages' messages (nav round N3) read the company and the member's flags from here
  const fixScope = useMemo(() => ({ companyId: company.id, can: data.can, owner: data.role === "owner" }), [company.id, data.can, data.role]);

  // Phone drawer: Escape closes it and gives the focus back to the menu button; opening it puts the focus on its close button.
  const [menuOpen, setMenuOpen] = useState(false);
  const menuId = useId();
  const menuButton = useRef<HTMLButtonElement>(null);
  const closeButton = useRef<HTMLButtonElement>(null);
  // the browser's back button changes the route without a click on the drawer: it closes with the route (E5-M7)
  const [drawerPath, setDrawerPath] = useState(pathname);
  if (drawerPath !== pathname) {
    setDrawerPath(pathname);
    setMenuOpen(false);
  }
  useEffect(() => {
    if (!menuOpen) return;
    closeButton.current?.focus();
    // the page behind the open drawer does not scroll under a touch on the scrim (E5-M7)
    const overflow = document.body.style.overflow;
    document.body.style.overflow = "hidden";
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape") return;
      setMenuOpen(false);
      menuButton.current?.focus();
    };
    document.addEventListener("keydown", onKey);
    // past the drawer's breakpoint (app.css: the menu stands beside the page from 1024px) there is no drawer: release it and its scroll lock
    const wide = window.matchMedia("(min-width: 1024px)");
    const onWide = () => { if (wide.matches) setMenuOpen(false); };
    wide.addEventListener("change", onWide);
    return () => {
      wide.removeEventListener("change", onWide);
      document.body.style.overflow = overflow;
      document.removeEventListener("keydown", onKey);
    };
  }, [menuOpen]);
  const closeMenu = () => setMenuOpen(false);

  // Desktop (from 1024px): the menu folds to a strip of its icons and back, from the button at its head or Ctrl+B (⌘B on a Mac). The
  // choice is kept in a cookie the server reads, so the next page opens the same way with no jump. The phone's drawer is not affected.
  const [folded, setFolded] = useState(foldedAtLoad);
  const toggleFold = () => setFolded((f) => {
    document.cookie = `${MENU_FOLD_COOKIE}=${f ? "open" : "folded"}; path=/; max-age=31536000; samesite=lax`;
    return !f;
  });
  // ⌘ on a Mac, Ctrl elsewhere: read in the browser only (the server's render, and its first hydration, say Ctrl)
  const mac = useSyncExternalStore(noSubscribe, () => /Mac|iPhone|iPad/.test(navigator.platform), () => false);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (!(e.ctrlKey || e.metaKey) || e.altKey || e.shiftKey || !isKeyB(e)) return;
      // a field being written in keeps its own Ctrl+B; the fold is for the desktop layout only
      const el = e.target as HTMLElement | null;
      if (el?.isContentEditable || el?.closest("input, textarea, select")) return;
      if (!window.matchMedia("(min-width: 1024px)").matches) return;
      e.preventDefault();
      toggleFold();
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, []);
  const foldLabel = folded ? t("shell.unfoldMenu") : t("shell.foldMenu");
  // One tip beside the menu, on hover and on keyboard focus: the fold button's name and shortcut, and in the folded strip the name of
  // each icon. It is fixed to the page just past the menu's edge (inside the menu its scrolling box would cut it off).
  const [tip, setTip] = useState<{ text: string; keys?: string; top: number; start: number } | null>(null);
  const showTip = (e: { target: EventTarget | null }) => {
    const target = e.target as HTMLElement | null;
    const side = target?.closest<HTMLElement>(".mz-sidebar");
    const fold = target?.closest<HTMLElement>(".mz-sidebar__fold");
    const el = fold ?? (folded ? target?.closest<HTMLElement>(".mz-menu__link, .mz-sidebar__foot .mz-btn") : null);
    const text = fold ? foldLabel : el?.textContent?.trim();
    if (!el || !side || !text) return setTip(null);
    const r = el.getBoundingClientRect();
    const s = side.getBoundingClientRect();
    const rtl = getComputedStyle(side).direction === "rtl";
    setTip({ text, keys: fold ? (mac ? "⌘ B" : t("shell.foldShortcut")) : undefined, top: r.top + r.height / 2, start: (rtl ? window.innerWidth - s.left : s.right) + 8 });
  };
  const hideTip = () => setTip(null);

  // The alerts bell (T7-D): counts read after the page is idle (never awaited by a page), kept 10 minutes per company, user and branch;
  // a failed read shows no count. The rate and the subscription come from what the shell already has.
  const alerts = useAlertItems({
    companyId: company.id, userId, branchId: scope.current, rateStale: rate?.stale === true, canRates,
    subscriptionDaysLeft: subscriptionDaysLeft(data.renewal), canSettings: data.can.settings,
  });
  const [alertsOpen, setAlertsOpen] = useState(false);
  const [alertsUsed, setAlertsUsed] = useState(false);
  const openAlerts = () => { setAlertsUsed(true); setAlertsOpen(true); };
  const warmAlerts = () => void loadAlertsPanel();

  // Only modules that exist and are enabled appear (D5); the hub pages read the same list.
  const areas = navAreas(data).map((a) => ({ ...a, label: t(a.label), sections: a.sections.map((s) => ({ ...s, label: t(s.label) })) }));

  // T005 Task 10b (owner decision 4): within 7 days of the end, in the grace and when read-only, a banner with the way to «الاشتراك»
  // (the owner) or «ask the owner» (everyone else); otherwise the earlier status banners (the trial's dismissible reminder)
  const renewal = data.renewal ?? null;
  const banner = renewal ? null : bannerFor(company.status, data.trialDaysLeft);
  const rateValue = rate ? fmtRate(rate.rate) : null;

  return (
    <AudienceProvider role={data.role}>
      <div className={`mz-app${menuOpen ? " is-menu-open" : ""}${folded ? " is-folded" : ""}`}>
        <a className="mz-skip" href="#main">
          {t("common.skipToContent")}
        </a>
        <header className="mz-mobilebar" inert={menuOpen}>
          <button
            ref={menuButton}
            type="button"
            className="mz-mobilebar__menu"
            aria-expanded={menuOpen}
            aria-controls={menuId}
            aria-label={t("shell.openMenu")}
            onClick={() => setMenuOpen(true)}
          >
            <Icon name="menu" />
          </button>
          <Link href={home} className="mz-brand-link">
            {logos.top}
          </Link>
          <span className="mz-mobilebar__spacer" />
          <AlertsBell items={alerts} onOpen={openAlerts} onWarm={warmAlerts} />
          {/* a glance at today's rate; it is changed from the menu */}
          <span className="mz-mobilebar__rate">
            <span className="mz-rate__label">{t("rate.short")}</span>
            {rateValue ? <bdi className="mz-amount" dir="ltr">{rateValue}</bdi> : <span className="mz-rate__label">{t("rate.none")}</span>}
          </span>
        </header>
        {/* the dimmed page behind the open drawer: a tap on it closes the drawer (keyboard: Escape or the close button) */}
        {menuOpen ? <button type="button" className="mz-sidebar__scrim" tabIndex={-1} aria-hidden="true" onClick={closeMenu} /> : null}
        <aside id={menuId} className="mz-sidebar" aria-label={t("shell.menu")}
          onPointerOver={showTip} onPointerLeave={hideTip} onFocus={showTip} onBlur={hideTip} onScroll={hideTip}>
          <div className="mz-sidebar__head">
            <Link href={home} className="mz-sidebar__brand" onClick={closeMenu}>
              {logos.side}
              <span className="mz-sidebar__tagline">{t("brand.tagline")}</span>
            </Link>
            <button ref={closeButton} type="button" className="mz-sidebar__close" aria-label={t("shell.closeMenu")} onClick={closeMenu}>
              <Icon name="close" />
            </button>
            {/* desktop only (app.css): fold the menu to its icons, or unfold it; the name and the shortcut show beside it on hover and focus */}
            <button type="button" className="mz-sidebar__fold" aria-expanded={!folded} aria-controls={menuId}
              aria-keyshortcuts={mac ? "Meta+B" : "Control+B"} aria-label={foldLabel} onClick={() => { setTip(null); toggleFold(); }} data-testid="menu-fold">
              <Icon name={folded ? "panelUnfold" : "panelFold"} flip />
            </button>
          </div>
          {/* the phone drawer's copy of the company and branch (the desktop's are in the top bar; app.css shows one of the two). The rate's
              dialog lives here at every width: the top bar's button, a page's notice and the bell's row all open it. */}
          <div className="mz-sidebar__context">
            <label className="mz-sidebar__label" htmlFor="company-switcher-menu">
              {t("shell.company")}
            </label>
            <select id="company-switcher-menu" className="mz-field__input" value={company.id} onChange={(e) => switchCompany(e.target.value)}>
              {companyOptions}
            </select>
            <label className="mz-sidebar__label" htmlFor="branch-switcher-menu">
              {t("shell.branch")}
            </label>
            <select id="branch-switcher-menu" className="mz-field__input" value={branchId} onChange={(e) => setBranchId(e.target.value)}>
              {branchOptions}
            </select>
            <RateWidget companyId={company.id} rate={rate} canEdit={data.can.rates} open={rateOpen} onOpenChange={setRateOpen} />
          </div>
          <SideMenu
            areas={areas}
            label={t("shell.nav")}
            toggleLabel={(name) => t("shell.sectionsOf", { name })}
            branchId={scope.current}
            onNavigate={closeMenu}
          />
          <div className="mz-sidebar__foot">
            <LocaleToggle inMenu />
            <button
              type="button"
              className="mz-btn"
              onClick={() => { setMenuOpen(false); setLeaving(true); }}
            >
              <Icon name="logout" />
              <span className="mz-sidebar__foot-text">{t("auth.logout")}</span>
            </button>
          </div>
        </aside>
        {tip ? (
          <span className="mz-sidebar__tip" aria-hidden="true" style={{ top: tip.top, insetInlineStart: tip.start }}>
            {tip.text}{tip.keys ? <kbd>{tip.keys}</kbd> : null}
          </span>
        ) : null}
        {leaving ? (
          <SignOutDialog onClose={() => setLeaving(false)} onOut={() => {
            // a sale kept for the round trip belongs to this member (review N3 I-1): the next one on this tab never sees it
            dropSales(window.sessionStorage);
            forget();
            forgetTillSession(window.localStorage);
            // a document load, not the router: its cache may hold this session's redirects for the next account (final fix wave 2)
            leaveByDocument("/login", window.location);
          }} />
        ) : null}
        <div className="mz-column">
        {/* desktop only (app.css): where you are and what needs you, above every page; never on paper */}
        <header className="mz-topbar mz-no-print" aria-label={t("shell.context")}>
          <span className="mz-topbar__field" title={company.name}>
            <Icon name="building" />
            <label className="mz-topbar__name" htmlFor="company-switcher">{t("shell.company")}</label>
            <select id="company-switcher" className="mz-topbar__select" value={company.id} onChange={(e) => switchCompany(e.target.value)}>
              {companyOptions}
            </select>
            <Icon name="chevronDown" />
          </span>
          <span className="mz-topbar__sep" aria-hidden="true">/</span>
          <span className="mz-topbar__field" title={branchName}>
            <Icon name="store" />
            <label className="mz-topbar__name" htmlFor="branch-switcher">{t("shell.branch")}</label>
            <select id="branch-switcher" className="mz-topbar__select" value={branchId} onChange={(e) => setBranchId(e.target.value)}>
              {branchOptions}
            </select>
            <Icon name="chevronDown" />
          </span>
          <span className="mz-topbar__spacer" />
          <RateWidget companyId={company.id} rate={rate} canEdit={data.can.rates} open={rateOpen} onOpenChange={setRateOpen} place="top" />
          <AlertsBell items={alerts} onOpen={openAlerts} onWarm={warmAlerts} />
        </header>
        <main id="main" className="mz-main" inert={menuOpen}>
          <div className="mz-stack mz-stack--lg">
            {/* back to the step before, and where this page sits (every page of the app) */}
            <PageTrail areas={navAreas(data)} branchId={scope.current} />
            {/* the trial's days are a reminder: it closes itself; a status that blocks work (ended, suspended…) stays */}
            {renewal ? (
              // fix round 1: a suspended company is told to contact Mizan, with no pay link (m5); the link carries the way back (m11)
              <Banner noPrint tone={renewal.tone} action={renewal.key === "suspended" ? null : data.can.settings
                ? <Link className="mz-btn" href={hrefWithBranch(`/${company.id}/settings/subscription${pathname.endsWith("/settings/subscription") ? "" : `?return=${encodeURIComponent(hrefWithBranch(pathname, scope.current))}`}`, scope.current)} data-testid="renewal-link">{t("billing.banner.action")}</Link>
                : <span className="mz-meta">{t("billing.banner.askOwner")}</span>}>
                <span data-testid="renewal-banner">{t(`billing.banner.${renewal.key}`, { days: renewal.days })}</span>
              </Banner>
            ) : null}
            {banner?.key === "banner.trial" ? (
              <TimedBanner tone="info" dismissKey={`trial:${company.id}:${data.trialDaysLeft}`} closeLabel={t("common.dismiss")}>
                {t(banner.key, { days: Math.max(0, data.trialDaysLeft ?? 0) })}
              </TimedBanner>
            ) : banner ? (
              <Banner noPrint tone={banner.tone}>{t(banner.key, { days: Math.max(0, data.trialDaysLeft ?? 0) })}</Banner>
            ) : null}
            {/* I3: the permissions could not be read; the menus show only Home until a reload reads them */}
            {data.permissionsUnavailable ? <Banner noPrint tone="warn">{t("shell.permissionsUnavailable")}</Banner> : null}
            {rate?.stale ? (
              <TimedBanner
                tone="warn"
                dismissKey={`rate:${company.id}:${rate.effectiveAt}`}
                closeLabel={t("common.dismiss")}
                action={
                  data.can.rates ? (
                    <button type="button" className="mz-btn" onClick={() => setRateOpen(true)}>
                      {t("rate.updateNow")}
                    </button>
                  ) : null
                }
              >
                {t("rate.stale")}
              </TimedBanner>
            ) : rate === null && data.can.rates ? (
              // no rate was ever entered (C18, nav round N3): every dollar price, payment and report waits for the first one
              <TimedBanner
                tone="warn"
                dismissKey={`rate-missing:${company.id}`}
                closeLabel={t("common.dismiss")}
                action={<button type="button" className="mz-btn" onClick={() => setRateOpen(true)}>{t("rate.enterNow")}</button>}
              >
                {t("rate.missing")}
              </TimedBanner>
            ) : null}
            <FixScope.Provider value={fixScope}>{children}</FixScope.Provider>
          </div>
        </main>
        </div>
        {alertsUsed ? (
          // on paper the open panel would lie over the document; display:contents keeps the wrapper out of the shell's grid
          <div className="mz-no-print" style={{ display: "contents" }}>
          <Dialog open={alertsOpen} onClose={() => setAlertsOpen(false)} title={t("alerts.title")} closeLabel={t("alerts.close")}>
            <Suspense fallback={null}>
              <AlertsPanel items={alerts} onClose={() => setAlertsOpen(false)} onRate={() => setRateOpen(true)} />
            </Suspense>
          </Dialog>
          </div>
        ) : null}
      </div>
    </AudienceProvider>
  );
}

function bannerFor(status: ShellData["company"]["status"], days: number | null) {
  if (status === "trial") {
    return days !== null && days <= 0
      ? ({ tone: "warn", key: "banner.trialEnded" } as const)
      : ({ tone: "info", key: "banner.trial" } as const);
  }
  if (status === "past_due") return { tone: "warn", key: "banner.past_due" } as const;
  if (status === "read_only") return { tone: "info", key: "banner.read_only" } as const;
  if (status === "suspended") return { tone: "error", key: "banner.suspended" } as const;
  return null;
}
