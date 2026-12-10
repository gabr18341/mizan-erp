"use client";

import { SerwistProvider } from "@serwist/turbopack/react";
import { useTranslations } from "next-intl";
import { useEffect, useMemo, useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Link } from "@/components/ui/Link";
import { Select, TextInput } from "@/components/ui/inputs";
import { Stack } from "@/components/ui/layout";
import { PageHeader, Text } from "@/components/ui/text";
import { createPinGuard } from "@/pos/pin";
import { terminalCompanyKey } from "@/pos/device-terminals";
import { getMeta } from "@/pos/local-repository";
import { markAutoReload, mayAutoReload } from "@/pos/reload-guard";
import { isTillPage } from "@/pos/sw-cache-rule";
import { createTerminal } from "@/pos/terminal";
import type { Terminal, TerminalStatus } from "@/pos/terminal";
import type { LocalUser } from "@/pos/types";
import { syncPosBatchAction } from "../actions";
import { useMemberLabel } from "./member-label";
import { PosTill } from "./PosTill";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// the device's memory of its terminal, shared with the «نقطة البيع» page that registers the device (one mechanism)
const companyKey = terminalCompanyKey;
const cashierKey = (terminalId: string) => `mizan-pos-cashier:${terminalId}`;

/** The till of another terminal of the company (a full load: its own page, state and service worker scope). */
const oldTill = (terminalId: string, companyId: string) => `/pos/${encodeURIComponent(terminalId)}?company=${encodeURIComponent(companyId)}`;

/** The company of a terminal: from the link (?company=) the first time, then remembered on the device (an offline reload). */
function resolveCompany(terminalId: string): string | null {
  const fromUrl = new URLSearchParams(window.location.search).get("company");
  if (fromUrl && UUID.test(fromUrl)) {
    window.localStorage.setItem(companyKey(terminalId), fromUrl);
    return fromUrl;
  }
  const saved = window.localStorage.getItem(companyKey(terminalId));
  return saved && UUID.test(saved) ? saved : null;
}

/**
 * Keeps this page (and only it) available offline: the HTML of the till is stored at once, the scripts are precached by the worker.
 * Only the till's own page is stored: a redirect (an ended session sends the request to the sign-in page) or an error page is
 * never kept under the till's address (fix wave 3 item 9; the service worker applies the same rule).
 */
async function keepOffline() {
  if (!("caches" in window) || !navigator.onLine) return;
  try {
    const path = window.location.pathname;
    const res = await fetch(path, { credentials: "same-origin", redirect: "manual" });
    if (!isTillPage(new URL(path, window.location.href).href, res)) return;
    const cache = await caches.open("mizan-pos-pages");
    await cache.put(path, res);
  } catch {
    // the next visit tries again
  }
}

export function PosApp({ terminalId }: { terminalId: string }) {
  const t = useTranslations("pos");
  // rendered in the browser only (the page loads it without SSR): the device's storage is read once, at mount
  const [setup] = useState(() => {
    const companyId = UUID.test(terminalId) ? resolveCompany(terminalId) : null;
    const terminal = companyId
      ? createTerminal({ companyId, terminalId, send: (batch) => syncPosBatchAction({ companyId, terminalId, batch }) })
      : null;
    return { companyId, terminal };
  });
  const { companyId, terminal } = setup;
  const [status, setStatus] = useState<TerminalStatus | null>(() => terminal?.status() ?? null);
  const [cashier, setCashier] = useState<string | null>(() => window.sessionStorage.getItem(cashierKey(terminalId)));

  // a member removed or deactivated since they signed in on the till (the refreshed member list no longer has them): back to the lock
  const version = status?.dataVersion ?? 0;
  useEffect(() => {
    if (!terminal || !cashier || version === 0) return;
    void terminal.db.users.get(cashier).then((u) => {
      if (!u?.pos_pin_hash) {
        window.sessionStorage.removeItem(cashierKey(terminalId));
        setCashier(null);
      }
    });
  }, [terminal, cashier, version, terminalId]);

  // a new build is on the server: on the lock screen nothing is in progress, so reload now (the till reloads when its sale is empty)
  const updateReady = !!status?.updateReady;
  useEffect(() => {
    if (updateReady && !cashier && navigator.onLine && mayAutoReload(window.sessionStorage, Date.now(), null)) {
      markAutoReload(window.sessionStorage, Date.now());
      window.location.reload();
    }
  }, [updateReady, cashier]);

  useEffect(() => {
    if (!terminal) return;
    const off = terminal.subscribe(setStatus);
    void terminal.start().then(keepOffline);
    return () => {
      off();
      terminal.stop();
    };
  }, [terminal]);

  const signIn = (memberId: string | null) => {
    if (memberId) window.sessionStorage.setItem(cashierKey(terminalId), memberId);
    else window.sessionStorage.removeItem(cashierKey(terminalId));
    setCashier(memberId);
  };

  let body;
  if (companyId === null || !terminal) {
    // the device is not known (no link opened here yet): the way in is «نقطة البيع» in the app, which registers or opens the device
    body = (
      <Centered title={t("unknownTerminal")}>
        <Alert tone="error">{t("unknownTerminalHint")}</Alert>
        <Link tap href="/">{t("backToApp")}</Link>
      </Centered>
    );
  } else if (!status || status.phase === "loading") {
    body = <Centered title={t("loading")} />;
  } else if (status.phase === "needs_online") {
    body = <Centered title={t("needsOnline")}><Alert tone="warning">{t("needsOnlineHint")}</Alert></Centered>;
  } else if (status.phase === "failed") {
    body = (
      <Centered title={t("cannotOpen")}>
        <Alert tone="error">{t.has(`openErrors.${status.error}`) ? t(`openErrors.${status.error}`) : t("openErrors.other")}</Alert>
        {/* not approved yet, or revoked: the app's «نقطة البيع» page shows this device's state, who approves it, and the approve button
            for them (the till cannot know the member's permissions before its first load); «حدّث» once it is approved (C5, nav N3) */}
        {status.error === "TERMINAL_NOT_ACTIVE" ? (
          <>
            <Link tap href={`/${companyId}/pos`}>{t("openDevicePage")}</Link>
            <Button onClick={() => window.location.reload()}>{t("refreshNow")}</Button>
          </>
        ) : null}
        {/* the device's database still holds another terminal's unsent documents (nav N3): which, how many, and its address */}
        {status.switchRefused ? (
          <>
            <Text>{status.switchRefused.terminal.code
              ? t("switch.named", { count: status.switchRefused.unsent, name: status.switchRefused.terminal.name ?? "", code: status.switchRefused.terminal.code })
              : t("switch.unnamed", { count: status.switchRefused.unsent })}</Text>
            {/* a full load: the till of that terminal is its own page (its own state, service worker scope) */}
            <Button variant="primary" onClick={() => window.location.assign(oldTill(status.switchRefused!.terminal.id, companyId))}>
              {t("switch.openOld")}
            </Button>
          </>
        ) : null}
        {status.error === "TERMINAL_SWITCHED" ? <Button onClick={() => window.location.reload()}>{t("refreshNow")}</Button> : null}
      </Centered>
    );
  } else if (!cashier) {
    body = <CashierLock terminal={terminal} companyId={companyId} version={status.dataVersion} onSignIn={signIn} />;
  } else {
    body = <PosTill terminal={terminal} status={status} cashierMemberId={cashier} onSignOut={() => signIn(null)} />;
  }

  return (
    <SerwistProvider swUrl="/serwist/sw.js" options={{ scope: "/pos/" }} reloadOnOnline={false} cacheOnNavigation={false}>
      {status?.blocked ? <BlockedBanner code={status.blocked} companyId={companyId} /> : null}
      {/* the device was another terminal before (review N3 m-7): what that terminal left behind */}
      {status?.switched && (status.switched.heldCleared > 0 || status.switched.shiftOpen) ? (
        <Banner tone="info">
          {[status.switched.shiftOpen ? t("switch.shiftOpen", { code: status.switched.from.code ?? "—" }) : null,
            status.switched.heldCleared > 0 ? t("switch.heldCleared", { count: status.switched.heldCleared }) : null].filter(Boolean).join(" ")}
        </Banner>
      ) : null}
      {body}
    </SerwistProvider>
  );
}

/** Why selling stopped (the server's answer), and that nothing sold is lost. */
function BlockedBanner({ code, companyId }: { code: string; companyId: string | null }) {
  const t = useTranslations("pos");
  const why = t.has(`openErrors.${code}`) ? t(`openErrors.${code}`) : t("openErrors.other");
  const action = code === "NOT_AUTHENTICATED"
    ? <Link href={`/login?next=${encodeURIComponent(window.location.pathname + window.location.search)}`}>{t("signInAgain")}</Link>
    // the device is no longer approved: its page in the app says who approves it (round 1, minor 8)
    : code === "TERMINAL_NOT_ACTIVE" && companyId ? <Link href={`/${companyId}/pos`}>{t("openDevicePage")}</Link> : undefined;
  return (
    <Banner tone="error" action={action}>
      {`${t("blocked.title")}: ${why} ${t("blocked.kept")}`}
    </Banner>
  );
}

function Centered({ title, children }: { title: string; children?: ReactNode }) {
  return (
    <Stack gap="lg">
      <Card>
        <Stack>
          <PageHeader title={title} />
          {children}
        </Stack>
      </Card>
    </Stack>
  );
}

/**
 * Who sells on this device: a member of the cached list with a POS PIN, checked offline (5 wrong PINs lock that member 5 minutes).
 * The POS PIN is set by each member in their own settings in the app (round 1, I-3: never here, on a screen shared by everyone at
 * the till); this screen only says where, and picks a new PIN up with the next refresh.
 */
function CashierLock({ terminal, companyId, version, onSignIn }: { terminal: Terminal; companyId: string; version: number; onSignIn: (memberId: string) => void }) {
  const t = useTranslations("pos");
  const [users, setUsers] = useState<LocalUser[]>([]);
  const [member, setMember] = useState("");
  const [pin, setPin] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  const guard = useMemo(() => createPinGuard({ db: terminal.db }), [terminal]);
  const label = useMemberLabel();

  useEffect(() => {
    void (async () => {
      const all = (await terminal.db.users.toArray()).filter((u) => u.pos_pin_hash && u.permissions.includes("pos.use"));
      const me = await getMeta<string | null>(terminal.db, "me");
      setUsers(all);
      setMember((m) => (all.some((u) => u.member_id === m) ? m : (all.find((u) => u.user_id === me) ?? all[0])?.member_id ?? ""));
    })();
  }, [terminal, version]);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!member || !pin) return setError(t("lock.required"));
    setPending(true);
    try {
      const locked = await guard.lockedUntil(member);
      if (locked) return setError(t("lock.locked", { minutes: Math.max(1, Math.ceil((locked - Date.now()) / 60_000)) }));
      if (await guard.verify(member, pin)) onSignIn(member);
      else setError((await guard.lockedUntil(member)) ? t("lock.locked", { minutes: 5 }) : t("lock.wrong"));
    } finally {
      setPin("");
      setPending(false);
    }
  }

  return (
    <Centered title={t("lock.title")}>
      {users.length === 0 ? (
        <Alert tone="warning">{t("lock.noUsers")}</Alert>
      ) : (
        <Form onSubmit={submit}>
          <Select label={t("lock.cashier")} value={member} onChange={(e) => setMember(e.target.value)}
            options={users.map((u) => ({ value: u.member_id, label: label(u) }))} />
          <TextInput label={t("lock.pin")} type="password" inputMode="numeric" autoComplete="off" dir="ltr" value={pin}
            onChange={(e) => setPin(e.target.value)} error={error ?? undefined}
            data-1p-ignore="true" data-lpignore="true" data-bwignore="true" data-form-type="other" />
          <Button type="submit" variant="primary" pending={pending}>{t("lock.start")}</Button>
        </Form>
      )}
      <Text variant="meta">{t("lock.whereToSet")}</Text>
      <Link href={`/${companyId}/settings/pos-pin`}>{t("lock.openSettings")}</Link>
      <Button variant="ghost" onClick={() => void terminal.refresh()}>{t("lock.refresh")}</Button>
    </Centered>
  );
}
