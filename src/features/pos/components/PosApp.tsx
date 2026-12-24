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
import { closedHref } from "@/lib/actions/closed-session";
import { TextInput } from "@/components/ui/inputs";
import { Row } from "@/components/ui/layout";
import { Stack } from "@/components/ui/layout";
import { PageHeader, Text } from "@/components/ui/text";
import { createPinGuard } from "@/pos/pin";
import { terminalCompanyKey } from "@/pos/device-terminals";
import { cashierKey } from "@/pos/hand-over";
import { markAutoReload, mayAutoReload } from "@/pos/reload-guard";
import { isTillPage } from "@/pos/sw-cache-rule";
import { createTerminal } from "@/pos/terminal";
import type { Terminal, TerminalStatus } from "@/pos/terminal";
import type { LocalUser } from "@/pos/types";
import { syncPosBatchAction } from "../actions";
import { companyLogoAction } from "@/features/platform/actions";
import { useMemberLabel } from "./member-label";
import { PosTill } from "./PosTill";
import { signOutOfTill } from "./till-sign-out";
import { tillLogo, tillSend, tillThumbs } from "./till-transport";
import { ParkedMovements } from "./PosParked";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// the device's memory of its terminal, shared with the «نقطة البيع» page that registers the device (one mechanism)
const companyKey = terminalCompanyKey;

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
      ? createTerminal({ companyId, terminalId, send: tillSend(companyId, terminalId, syncPosBatchAction), fetchLogo: tillLogo(companyId, companyLogoAction), fetchThumbs: tillThumbs(companyId) })
      : null;
    return { companyId, terminal };
  });
  const { companyId, terminal } = setup;
  const [status, setStatus] = useState<TerminalStatus | null>(() => terminal?.status() ?? null);
  const [unlocked, setUnlocked] = useState<string | null>(() => window.sessionStorage.getItem(cashierKey(terminalId)));
  // O41: the till sells only as the member signed in on the device (status.me). A till unlocked for anyone else (a cashier signed in by PIN
  // on a build before O41, or an account that changed since) is locked again: the lock screen re-unlocks only the signed-in member
  const me = status?.me;
  const stale = unlocked !== null && me !== undefined && unlocked !== me;
  if (stale) setUnlocked(null); // adjusted while rendering: never unlocked again without the PIN, even if `me` comes back to them
  const cashier = !stale && me !== undefined ? unlocked : null;
  useEffect(() => {
    const kept = window.sessionStorage.getItem(cashierKey(terminalId));
    if (kept !== null && me !== undefined && kept !== me) window.sessionStorage.removeItem(cashierKey(terminalId));
  }, [me, terminalId]);

  // a member removed or deactivated since they signed in on the till (the refreshed member list no longer has them): back to the lock
  const version = status?.dataVersion ?? 0;
  useEffect(() => {
    if (!terminal || !cashier || version === 0) return;
    void terminal.db.users.get(cashier).then((u) => {
      if (!u?.pos_pin_hash) {
        window.sessionStorage.removeItem(cashierKey(terminalId));
        setUnlocked(null);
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

  /** the lock's «اخرج لتدخل بحساب آخر» opens the till on the hand-over itself, after the cashier's own PIN (round 1, D1) */
  const [handOverFirst, setHandOverFirst] = useState(false);
  const unlock = (memberId: string, handOver = false) => {
    window.sessionStorage.setItem(cashierKey(terminalId), memberId);
    setHandOverFirst(handOver);
    setUnlocked(memberId);
  };
  const signOut = () => (terminal ? signOutOfTill(terminalId, terminal.db) : Promise.resolve(false));

  let body;
  if (companyId === null || !terminal) {
    // the device is not known (no link opened here yet): the way in is «نقطة البيع» in the app, which registers or opens the device
    body = (
      <Centered title={t("unknownTerminal")}>
        <Alert tone="error">{t("unknownTerminalHint")}</Alert>
        <Link tap href="/">{t("backToApp")}</Link>
      </Centered>
    );
  } else if (!status || status.phase === "loading" || (status.phase === "ready" && status.me === undefined)) {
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
  } else if (status.identity === "unconfirmed") {
    // round 1, D3: no name, no unlock, no sale until the server has named the account signed in (or, offline, the browser's marker vouches
    // that the cached account's session is still this browser's)
    body = (
      <Centered title={status.online ? t("identity.checking") : t("identity.offlineTitle")}>
        <Alert tone={status.online ? "info" : "warning"}>{status.online ? t("identity.checkingHint") : t("identity.offlineHint")}</Alert>
        {status.online ? <Button onClick={() => void terminal.refresh()}>{t("identity.retry")}</Button> : null}
      </Centered>
    );
  } else if (status.foreign) {
    body = <ForeignQueue terminal={terminal} status={status} companyId={companyId} onSignOut={signOut} />;
  } else if (status.foreignShift) {
    body = <ForeignShift terminal={terminal} status={status} companyId={companyId} onSignOut={signOut} />;
  } else if (!cashier) {
    body = <CashierLock terminal={terminal} status={status} companyId={companyId} me={status.me ?? null} version={status.dataVersion} onUnlock={unlock} onSignOut={signOut} />;
  } else {
    body = <PosTill terminal={terminal} status={status} cashierMemberId={cashier} onSignOut={signOut} startWithHandOver={handOverFirst} />;
  }

  return (
    <SerwistProvider swUrl="/serwist/sw.js" options={{ scope: "/pos/" }} reloadOnOnline={false} cacheOnNavigation={false}>
      {status?.blocked ? <BlockedBanner code={status.blocked} partial={!!status.readOnlyPartial} companyId={companyId} /> : null}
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

/**
 * Why selling stopped (the server's answer), and that nothing sold is lost. partial (T005 task 2): the subscription ended, the sales made
 * before it were uploaded and the later ones wait on the device: no new sale, the owner renews.
 */
function BlockedBanner({ code, partial, companyId }: { code: string; partial: boolean; companyId: string | null }) {
  const t = useTranslations("pos");
  if (code === "SUBSCRIPTION_READ_ONLY" && partial) return <Banner tone="error">{t("blocked.readOnlyPartial")}</Banner>;
  const why = t.has(`openErrors.${code}`) ? t(`openErrors.${code}`) : t("openErrors.other");
  const action = code === "NOT_AUTHENTICATED"
    ? <Link href={closedHref(window.location.pathname + window.location.search)}>{t("signInAgain")}</Link>
    // the device is no longer approved: its page in the app says who approves it (round 1, minor 8)
    : code === "TERMINAL_NOT_ACTIVE" && companyId ? <Link href={`/${companyId}/pos`}>{t("openDevicePage")}</Link> : undefined;
  // M7: who lifts it, where the reason alone does not say
  const who = t.has(`blocked.whoBy.${code}`) ? ` ${t(`blocked.whoBy.${code}`)}` : "";
  return (
    <Banner tone="error" action={action}>
      {`${t("blocked.title")}: ${why}${who} ${t("blocked.kept")}`}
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
 * Opens the till for the member signed in on the device, and only them (owner decision O41): their POS PIN, checked offline (5 wrong PINs
 * lock 5 minutes). There is no choice of another cashier: another cashier = the hand-over (close the shift, upload, sign out) and a
 * sign-in with their own account. The POS PIN is set by each member in their own settings in the app (round 1, I-3: never here, on a
 * screen shared by everyone at the till); this screen only says where, and picks a new PIN up with the next refresh.
 */
function CashierLock({ terminal, status, companyId, me, version, onUnlock, onSignOut }: {
  terminal: Terminal; status: TerminalStatus; companyId: string; me: string | null; version: number;
  onUnlock: (memberId: string, handOver?: boolean) => void; onSignOut: () => Promise<boolean>;
}) {
  const t = useTranslations("pos");
  const [user, setUser] = useState<LocalUser | null>(null);
  const [pin, setPin] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  /** «اخرج لتدخل بحساب آخر»: the same PIN, then the till opens on the hand-over (close the shift, upload, sign out: D1) */
  const [leaving, setLeaving] = useState(false);
  const guard = useMemo(() => createPinGuard({ db: terminal.db }), [terminal]);
  const label = useMemberLabel();

  useEffect(() => {
    void (async () => setUser(me ? ((await terminal.db.users.get(me)) ?? null) : null))();
  }, [terminal, me, version]);
  const canUnlock = !!user?.pos_pin_hash && !!user.permissions.includes("pos.use");

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!user || !pin) return setError(t("lock.required"));
    setPending(true);
    try {
      const locked = await guard.lockedUntil(user.member_id);
      if (locked) return setError(t("lock.locked", { minutes: Math.max(1, Math.ceil((locked - Date.now()) / 60_000)) }));
      if (await guard.verify(user.member_id, pin)) onUnlock(user.member_id, leaving);
      else setError((await guard.lockedUntil(user.member_id)) ? t("lock.locked", { minutes: 5 }) : t("lock.wrong"));
    } finally {
      setPin("");
      setPending(false);
    }
  }

  return (
    <Centered title={t("lock.title")}>
      {!user ? (
        <Alert tone="warning">{t("lock.unknownMe")}</Alert>
      ) : !user.pos_pin_hash || !user.permissions.includes("pos.use") ? (
        <Alert tone="warning">{t("lock.noPin", { name: label(user) })}</Alert>
      ) : (
        <Form onSubmit={submit}>
          <Text>{leaving ? t("lock.leaveHint", { name: label(user) }) : t("lock.signedInAs", { name: label(user) })}</Text>
          <TextInput label={t("lock.pin")} type="password" inputMode="numeric" autoComplete="off" dir="ltr" value={pin}
            onChange={(e) => setPin(e.target.value)} error={error ?? undefined}
            data-1p-ignore="true" data-lpignore="true" data-bwignore="true" data-form-type="other" />
          <Button type="submit" variant="primary" pending={pending}>{leaving ? t("lock.leaveStart") : t("lock.start")}</Button>
        </Form>
      )}
      <Text variant="meta">{t("lock.whereToSet")}</Text>
      <Link href={`/${companyId}/settings/pos-pin`}>{t("lock.openSettings")}</Link>
      {/* owner request: back to the company's dashboard, for the member signed in on the device (every member may open it; the page checks
          again with the browser's session). It needs the server: offline it says so instead */}
      {user ? (status.online ? <Link tap href={`/${companyId}`}>{t("dashboard.link")}</Link> : <Text variant="meta">{t("dashboard.offline")}</Text>) : null}
      <Button variant="ghost" onClick={() => void terminal.refresh()}>{t("lock.refresh")}</Button>
      <Text variant="meta">{t("lock.otherAccount")}</Text>
      {canUnlock ? (
        // D1: no exit that skips the hand-over: the cashier's own PIN, then close the shift, upload, sign out
        leaving ? <Button variant="ghost" onClick={() => setLeaving(false)}>{t("lock.leaveCancel")}</Button>
          : <Button onClick={() => { setError(null); setLeaving(true); }}>{t("lock.signOut")}</Button>
      ) : (
        // a member who cannot open the till has nothing of their own on it; still, never past a shift or an unsent document
        <SignOutButton label={t("lock.signOut")} unsent={status.unsent} shiftOpen={status.shiftOpen} onSignOut={onSignOut} />
      )}
    </Centered>
  );
}

/**
 * Sign out from a screen where this member sells nothing (the lock, a foreign queue or shift): only when none of THIS member's documents
 * waits (O41: signing out with unsent documents is not possible from the till; another member's are said by their own screen).
 */
function SignOutButton({ label, unsent, shiftOpen = false, onSignOut }: { label: string; unsent: number; shiftOpen?: boolean; onSignOut: () => Promise<boolean> }) {
  const t = useTranslations("pos");
  const [pending, setPending] = useState(false);
  const [failed, setFailed] = useState(false);
  if (unsent > 0) return <Text variant="meta">{t("foreign.ownUnsent")}</Text>;
  if (shiftOpen) return <Text variant="meta">{t("lock.shiftOpenNoExit")}</Text>;
  return (
    <>
      {failed ? <Alert tone="error">{t("handOver.signOutFailed")}</Alert> : null}
      <Button pending={pending} onClick={() => {
        setPending(true);
        void onSignOut().then((ok) => setFailed(!ok)).finally(() => setPending(false));
      }}>{label}</Button>
    </>
  );
}

/** The display name of a member the device knows (else the generic "unknown cashier" text). */
function useOwnerName(terminal: Terminal, memberId: string | null, version: number): string {
  const t = useTranslations("pos");
  const label = useMemberLabel();
  const [name, setName] = useState<string | null>(null);
  useEffect(() => {
    void (async () => {
      const u = memberId ? await terminal.db.users.get(memberId) : undefined;
      setName(u ? label(u) : null);
    })();
  }, [terminal, memberId, version, label]);
  return name ?? t("foreign.unknownOwner");
}

/**
 * O41: the device holds unsent documents of another member than the one signed in (an expired session, then another account's sign-in;
 * or a queue from before O41, written under PIN-switched cashiers). Only their owner's session uploads them, so nothing is sold here
 * until then. A supervisor (pos.sync.resolve) may upload them for review instead: the server refuses them (CASHIER_NOT_UPLOADER), and
 * they are discarded on the review board with a reason, the money entered as a back-office sale.
 */
function ForeignQueue({ terminal, status, companyId, onSignOut }: { terminal: Terminal; status: TerminalStatus; companyId: string; onSignOut: () => Promise<boolean> }) {
  const t = useTranslations("pos");
  const f = status.foreign!;
  const name = useOwnerName(terminal, f.owner, status.dataVersion);
  const [supervisor, setSupervisor] = useState(false);
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState(false);
  /** what the last «ارفعها للمراجعة» really did (round 1, I1 / D5): never "sent" unless the server answered for them */
  const [result, setResult] = useState<string | null>(null);
  useEffect(() => {
    void (async () => {
      const u = status.me ? await terminal.db.users.get(status.me) : undefined;
      setSupervisor(!!u?.permissions.includes("pos.sync.resolve"));
    })();
  }, [terminal, status.me, status.dataVersion]);
  async function upload() {
    setBusy(true);
    setResult(null);
    try {
      const r = await terminal.uploadForeign();
      const lines: string[] = [];
      if ("offline" in r && r.offline) lines.push(t("foreign.result.offline"));
      else if ("notConfirmed" in r) lines.push(t("foreign.result.notConfirmed"));
      else {
        const run = r as { foreignSent?: number; foreignSkipped?: number; stale?: boolean; busy?: boolean; stopped?: string; stuck?: string };
        lines.push(t("foreign.result.sent", { count: run.foreignSent ?? 0 }));
        if ((run.foreignSkipped ?? 0) > 0) lines.push(t("foreign.result.skipped", { count: run.foreignSkipped ?? 0, name }));
        if (run.stale) lines.push(t("foreign.result.stale"));
        else if (run.busy) lines.push(t("foreign.result.busy"));
        else if (run.stopped || run.stuck) lines.push(t("foreign.result.stopped"));
      }
      setResult(lines.join(" "));
    } finally {
      setBusy(false);
      setConfirming(false);
    }
  }
  return (
    <Centered title={t("foreign.title")}>
      <Alert tone="warning">{f.owner ? t("foreign.body", { count: f.count, name }) : t("foreign.bodyUnknown", { count: f.count })}</Alert>
      <ParkedMovements terminal={terminal} status={status} />
      {supervisor ? (
        <>
          <Text>{t("foreign.supervisor")}</Text>
          {confirming ? (
            <>
              <Text>{t("foreign.confirm", { name })}</Text>
              <Row>
                <Button variant="primary" pending={busy || status.syncing} onClick={() => void upload()}>{t("foreign.uploadForReview")}</Button>
                <Button onClick={() => setConfirming(false)} disabled={busy}>{t("cancel")}</Button>
              </Row>
            </>
          ) : (
            <Button disabled={busy || status.syncing} onClick={() => setConfirming(true)}>{t("foreign.uploadForReview")}</Button>
          )}
          {result ? <Alert tone="info">{result}</Alert> : null}
          <Link href={`/${companyId}/sales/pos-review`} newTab>{t("openReview")}</Link>
        </>
      ) : <Text variant="meta">{t("foreign.whoCan")}</Text>}
      <SignOutButton label={t("foreign.signOut")} unsent={status.unsent - f.count} onSignOut={onSignOut} />
    </Centered>
  );
}

/**
 * O41: the shift open on the device is another member's (its cashier left it open and another account signed in). The signed-in member
 * cannot sell in it nor close it on the device (the server refuses a close by anyone but its cashier there); its cashier closes it after
 * signing in, or a branch supervisor closes it online from the shifts page, and the till learns that from the server.
 */
function ForeignShift({ terminal, status, companyId, onSignOut }: { terminal: Terminal; status: TerminalStatus; companyId: string; onSignOut: () => Promise<boolean> }) {
  const t = useTranslations("pos");
  const s = status.foreignShift!;
  const name = useOwnerName(terminal, s.owner, status.dataVersion);
  const time = new Date(s.openedAt).toLocaleString("en-GB", { dateStyle: "short", timeStyle: "short" });
  return (
    <Centered title={t("foreignShift.title")}>
      <Alert tone="warning">{t("foreignShift.body", { name, time })}</Alert>
      <ParkedMovements terminal={terminal} status={status} />
      <Row>
        <Link href={`/${companyId}/sales/pos-shifts`} newTab>{t("foreignShift.openShifts")}</Link>
        <Button onClick={() => void terminal.refresh()}>{t("foreignShift.refresh")}</Button>
      </Row>
      <SignOutButton label={t("foreign.signOut")} unsent={status.pending} onSignOut={onSignOut} />
    </Centered>
  );
}
