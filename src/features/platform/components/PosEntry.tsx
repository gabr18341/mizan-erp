"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useEffect, useState, useSyncExternalStore } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FactGrid } from "@/components/ui/FactGrid";
import { Form } from "@/components/ui/Form";
import { TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { withReturn } from "@/lib/nav/return-path";
import {
  endRegistration, readTillLeftovers, registrationInFlight, rememberTerminal, startRegistration, terminalsOnDevice,
} from "@/pos/device-terminals";
import type { TillLeftovers } from "@/pos/device-terminals";
import type { TerminalRow } from "@/types/platform";
import { approveTerminalAction, findTerminalAction, registerTerminalAction } from "../actions";
import { deviceState, registerBlockedBy, registeredRow, terminalErrorKey, tillPath, withKnown } from "./terminal-model";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useNotify } from "@/lib/hooks/useNotify";

// The device's memory (local storage) read as one string: a stable snapshot for useSyncExternalStore; null while rendering on the server.
const subscribe = (onChange: () => void) => {
  window.addEventListener("storage", onChange);
  return () => window.removeEventListener("storage", onChange);
};

/**
 * «نقطة البيع» (nav round N2): THIS device's state and its one next step. Not registered → register it (terminal_register, pending);
 * waiting → who approves, and the approve button for a member who may (terminal_approve; the RPC decides); active → open the till;
 * revoked → say so (the server never reinstates a revoked terminal: the device is registered again as a new one). The terminals are
 * read under the member's session (RLS: his branches); which of them is this device comes from the device only (local storage, and
 * the till's own database).
 *
 * Round 1: a registration whose answer is lost is found again by its fingerprint and adopted, never registered twice (I-1); the
 * answer itself shows the waiting state at once (I-2); a device whose till still holds documents of an earlier terminal that never
 * reached the server is not registered again, since the till would upload them under the new terminal (I-3).
 */
export function PosEntry({ companyId, terminals, branches, canApprove, hasPosPin = null }: {
  companyId: string; terminals: TerminalRow[];
  /** the branches the member can see (names); a device registers at an active one, terminal_register checks pos.use there */
  branches: { id: string; name: string; active: boolean }[];
  /** terminals.manage (a hint: terminal_approve checks it at the terminal's branch) */
  canApprove: boolean;
  /** my_pin_status.has_pos_pin (nav round N4 item 7): true hides the «set your POS PIN» hint; null = unknown, the hint stays */
  hasPosPin?: boolean | null;
}) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("posEntry");
  const notify = useNotify();
  const te = useTranslations("settings.terminals.errors");
  const st = useTranslations("status.terminal");
  const ui = useUiMessages();
  const router = useRouter();
  const stored = useSyncExternalStore(subscribe, () => terminalsOnDevice(window.localStorage, companyId).join(","), () => null);
  // rows learnt from an answer before the page's refresh brings them (just registered, or adopted after a lost answer)
  const [known, setKnown] = useState<TerminalRow[]>([]);
  const [leftovers, setLeftovers] = useState<TillLeftovers | null | undefined>(undefined);
  const [lookedUp, setLookedUp] = useState(false);
  const [again, setAgain] = useState(false);
  const [msg, setMsg] = useErrorState<string | null>(null);
  const [pending, setPending] = useState(false);

  const adopt = (row: TerminalRow) => {
    rememberTerminal(window.localStorage, row.id, companyId);
    endRegistration(window.localStorage, companyId);
    setKnown((k) => [...k.filter((x) => x.id !== row.id), row]);
    setAgain(false);
    setMsg(null);
    // the form unmounts in this same render (the waiting state replaces it): the approve button there must not inherit its spinner
    // (nav N2 re-review NI-1)
    setPending(false);
    router.refresh();
  };

  // once, in the browser: what the till's database still holds, and a registration left without an answer (adopted if it arrived)
  useEffect(() => {
    let live = true;
    const fp = registrationInFlight(window.localStorage, companyId);
    void (fp ? findTerminalAction({ companyId, fingerprint: fp }).catch(() => undefined) : Promise.resolve(undefined)).then((r) => {
      if (!live) return;
      if (r?.ok && r.data) adopt(r.data);
      setLookedUp(true);
    });
    return () => { live = false; };
    // adopt only touches storage, state and the router: once per company
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [companyId]);

  // what the till's database holds; read again on «أعد المحاولة» when it could not be read (nav N2 re-review minor 2)
  const [readTry, setReadTry] = useState(0);
  useEffect(() => {
    let live = true;
    void readTillLeftovers(window.indexedDB, companyId).catch(() => null).then((l) => { if (live) setLeftovers(l); });
    return () => { live = false; };
  }, [companyId, readTry]);

  const all = withKnown(terminals, known);
  const ids = [...(stored ?? "").split(",").filter(Boolean), ...known.map((k) => k.id),
    // the till's own database names the terminal it last opened: this device, even if its local-storage key was lost
    ...(leftovers?.terminalId ? [leftovers.terminalId] : [])];
  const state = deviceState(ids, all);

  // waiting for approval: look again whenever the cashier comes back to this screen (round 1, minor 1)
  const waiting = state.kind === "pending";
  useEffect(() => {
    if (!waiting) return;
    const onVisible = () => { if (document.visibilityState === "visible") router.refresh(); };
    document.addEventListener("visibilitychange", onVisible);
    return () => document.removeEventListener("visibilitychange", onVisible);
  }, [waiting, router]);

  if (stored === null || leftovers === undefined || !lookedUp) return <Card><Text>{t("reading")}</Text></Card>;

  const branchName = (id: string) => branches.find((b) => b.id === id)?.name ?? "";
  const open = branches.filter((b) => b.active);
  const errorText = (r: ActionResult<unknown> | undefined, err?: unknown) =>
    r ? te(terminalErrorKey(r) ?? "other") : isStaleActionError(err) ? te("stale") : te("network");
  const blocked = registerBlockedBy(leftovers, all);

  async function register(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (pending) return;
    const data = new FormData(e.currentTarget);
    const branchId = String(data.get("branch") ?? "");
    const name = String(data.get("name") ?? "");
    if (!branchId) return setMsg(te("branchRequired"));
    // stored BEFORE the request leaves: a lost answer or a reload sends the same fingerprint next time (never a second terminal)
    const fingerprint = startRegistration(window.localStorage, companyId, () => crypto.randomUUID());
    setPending(true); setMsg(null);
    try {
      const r = await registerTerminalAction({ companyId, branchId, fingerprint, name });
      const row = r.ok ? registeredRow(r.data, branchId, name) : null;
      if (row) return adopt(row); // the button stays busy: the waiting state replaces the form at once
      if (!r.ok && r.code === "DUPLICATE" && (r.detail as { field?: string } | undefined)?.field === "fingerprint") {
        // the earlier attempt did arrive: take its terminal
        const found = await findTerminalAction({ companyId, fingerprint });
        if (found.ok && found.data) return adopt(found.data);
      }
      // the server answered: this attempt is over
      endRegistration(window.localStorage, companyId);
      setMsg(errorText(r));
      setPending(false);
    } catch (err) {
      // no answer: the attempt stays, the next press is safe (the same fingerprint)
      setMsg(isStaleActionError(err) ? te("stale") : te("networkRegister"));
      setPending(false);
    }
  }

  async function approve(terminalId: string) {
    setPending(true); setMsg(null);
    try {
      const r = await approveTerminalAction({ companyId, terminalId });
      if (r.ok) { notify.success(t("approvedHere")); router.refresh(); }
      else setMsg(errorText(r));
    } catch (err) {
      setMsg(errorText(undefined, err));
    } finally {
      setPending(false);
    }
  }

  const pinHint = hasPosPin === true ? null : (
    <Card>
      <Stack>
        <Text>{hasPosPin === false ? t("pinMissing") : t("pinHint")}</Text>
        <Actions>
          <Button icon="lock" href={keepBranch(withReturn(`/${companyId}/settings/pos-pin`, keepBranch(`/${companyId}/pos`)))}>{t("setPin")}</Button>
        </Actions>
      </Stack>
    </Card>
  );

  // the till still holds documents of an earlier terminal: registering now would send them under the new one
  const unreadable = leftovers === null ? (
    <Alert tone="warning" action={<Button variant="ghost" onClick={() => { setLeftovers(undefined); setReadTry((n) => n + 1); }}>{t("unreadable.retry")}</Button>}>
      {t("unreadable.text")}
    </Alert>
  ) : null;
  const blockedNotice = blocked ? (
    <Alert tone="warning">
      {blocked.terminal
        ? t("blocked.named", { count: blocked.unsent, code: blocked.terminal.code })
        : t("blocked.unnamed", { count: blocked.unsent })}
    </Alert>
  ) : null;

  if (state.kind === "none" || again) {
    return (
      <Stack gap="lg">
        <Card>
          <Form onSubmit={register}>
            <Heading>{t("register.title")}</Heading>
            <Text>{t("register.intro")}</Text>
            {unreadable}
            <ErrorAlert error={msg} />
            {blockedNotice ?? (open.length === 0 ? <Alert tone="warning">{t("register.noBranch")}</Alert> : (
              <>
                <SearchSelect name="branch" label={t("register.branch")} messages={ui.select} defaultValue={open.length === 1 ? open[0].id : ""} required
                  placeholder={open.length === 1 ? undefined : t("register.pickBranch")} options={open.map((b) => ({ value: b.id, label: b.name }))} />
                <TextInput name="name" label={t("register.name")} hint={t("register.nameHint")} maxLength={80} autoComplete="off" />
                <Actions>
                  <Button type="submit" variant="primary" icon="terminal" pending={pending}>{t("register.submit")}</Button>
                  {again ? <Button variant="ghost" onClick={() => { setAgain(false); setMsg(null); }}>{t("cancel")}</Button> : null}
                </Actions>
              </>
            ))}
          </Form>
        </Card>
        {pinHint}
      </Stack>
    );
  }

  const term = state.terminal;
  const facts = (
    <FactGrid items={[
      { label: t("facts.code"), value: <bdi dir="ltr">{term.code}</bdi> },
      { label: t("facts.name"), value: <bdi>{term.name}</bdi> },
      { label: t("facts.branch"), value: <bdi>{branchName(term.branchId)}</bdi> },
    ]} />
  );
  const badge = <StatusBadge tone={term.status === "active" ? "posted" : term.status === "pending" ? "draft" : "cancelled"}>{st(term.status)}</StatusBadge>;

  return (
    <Stack gap="lg">
      <Card>
        <Stack>
          <Heading>{t(`${state.kind}.title`)}</Heading>
          {badge}
          {facts}
          <ErrorAlert error={msg} />
          {state.kind === "pending" ? (
            <>
              <Text>{canApprove ? t("pending.youApprove") : t("pending.whoApproves")}</Text>
              <Actions>
                {canApprove ? <Button variant="primary" icon="check" pending={pending} onClick={() => void approve(term.id)}>{t("pending.approve")}</Button> : null}
                <Button variant={canApprove ? "secondary" : "primary"} onClick={() => router.refresh()}>{t("pending.refresh")}</Button>
              </Actions>
            </>
          ) : null}
          {state.kind === "active" ? (
            <>
              <Text>{t("active.intro")}</Text>
              <Actions>
                {/* a full load: the till is a page of its own (service worker, offline copy), not a step of this app */}
                <Button variant="primary" icon="terminal" onClick={() => window.location.assign(tillPath(companyId, term.id))}>{t("active.open")}</Button>
              </Actions>
            </>
          ) : null}
          {state.kind === "revoked" ? (
            <>
              <Text>{t("revoked.intro")}</Text>
              {blockedNotice ?? (
                <Actions>
                  <Button variant="primary" onClick={() => { setMsg(null); setAgain(true); }}>{t("revoked.registerAgain")}</Button>
                </Actions>
              )}
            </>
          ) : null}
        </Stack>
      </Card>
      {state.kind !== "revoked" ? pinHint : null}
    </Stack>
  );
}
