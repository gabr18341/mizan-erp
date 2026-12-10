"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState, useSyncExternalStore } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { FactGrid } from "@/components/ui/FactGrid";
import { Form } from "@/components/ui/Form";
import { Select, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Heading, Text } from "@/components/ui/text";
import type { ActionResult } from "@/lib/actions/result";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { withReturn } from "@/lib/nav/return-path";
import { rememberTerminal, terminalsOnDevice } from "@/pos/device-terminals";
import type { TerminalRow } from "@/types/platform";
import { approveTerminalAction, registerTerminalAction } from "../actions";
import { deviceState, terminalErrorKey, tillPath } from "./terminal-model";

// The device's memory (local storage) read as one string: a stable snapshot for useSyncExternalStore; null while rendering on the server.
const subscribe = (onChange: () => void) => {
  window.addEventListener("storage", onChange);
  return () => window.removeEventListener("storage", onChange);
};

/**
 * «نقطة البيع» (nav round N2): THIS device's state and its one next step. Not registered → register it (terminal_register, pending);
 * waiting → who approves, and the approve button for a member who may (terminal_approve; the RPC decides); active → open the till;
 * revoked → say so (the server never reinstates a revoked terminal: the device is registered again as a new one). The terminals are
 * read under the member's session (RLS: his branches); which of them is this device comes from local storage only.
 */
export function PosEntry({ companyId, terminals, branches, canApprove }: {
  companyId: string; terminals: TerminalRow[];
  /** the branches the member can see (names); a device registers at an active one, terminal_register checks pos.use there */
  branches: { id: string; name: string; active: boolean }[];
  /** terminals.manage (a hint: terminal_approve checks it at the terminal's branch) */
  canApprove: boolean;
}) {
  const t = useTranslations("posEntry");
  const te = useTranslations("settings.terminals.errors");
  const st = useTranslations("status.terminal");
  const router = useRouter();
  const stored = useSyncExternalStore(subscribe, () => terminalsOnDevice(window.localStorage, companyId).join(","), () => null);
  const [added, setAdded] = useState<string[]>([]);
  const [again, setAgain] = useState(false);
  const [msg, setMsg] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  // one random fingerprint per registration attempt, kept until the server answers it (a double press is a DUPLICATE, not two rows)
  const fingerprint = useRef<string | null>(null);

  if (stored === null) return <Card><Text>{t("reading")}</Text></Card>;
  const ids = [...stored.split(",").filter(Boolean), ...added];
  const state = deviceState(ids, terminals);
  const branchName = (id: string) => branches.find((b) => b.id === id)?.name ?? "";
  const open = branches.filter((b) => b.active);
  const errorText = (r: ActionResult<unknown> | undefined, err?: unknown) =>
    r ? te(terminalErrorKey(r) ?? "other") : isStaleActionError(err) ? te("stale") : te("network");

  async function register(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const data = new FormData(e.currentTarget);
    const branchId = String(data.get("branch") ?? "");
    if (!branchId) return setMsg(te("branchRequired"));
    fingerprint.current ??= crypto.randomUUID();
    setPending(true); setMsg(null);
    try {
      const r = await registerTerminalAction({ companyId, branchId, fingerprint: fingerprint.current, name: String(data.get("name") ?? "") });
      if (r.ok) {
        fingerprint.current = null;
        const id = String((r.data as { id: string }).id);
        rememberTerminal(window.localStorage, id, companyId);
        setAdded((a) => [...a, id]);
        setAgain(false);
        router.refresh();
        return;
      }
      // the earlier attempt reached the server but its answer was lost: a new attempt needs a new fingerprint
      if (r.code === "DUPLICATE") fingerprint.current = null;
      setMsg(errorText(r));
    } catch (err) {
      setMsg(errorText(undefined, err));
    } finally {
      setPending(false);
    }
  }

  async function approve(terminalId: string) {
    setPending(true); setMsg(null);
    try {
      const r = await approveTerminalAction({ companyId, terminalId });
      if (r.ok) router.refresh();
      else setMsg(errorText(r));
    } catch (err) {
      setMsg(errorText(undefined, err));
    } finally {
      setPending(false);
    }
  }

  const pinHint = (
    <Card>
      <Stack>
        <Text>{t("pinHint")}</Text>
        <Actions>
          <Button icon="lock" href={withReturn(`/${companyId}/settings/pos-pin`, `/${companyId}/pos`)}>{t("setPin")}</Button>
        </Actions>
      </Stack>
    </Card>
  );

  if (state.kind === "none" || again) {
    return (
      <Stack gap="lg">
        <Card>
          <Form onSubmit={register}>
            <Heading>{t("register.title")}</Heading>
            <Text>{t("register.intro")}</Text>
            {msg ? <Alert tone="error">{msg}</Alert> : null}
            {open.length === 0 ? <Alert tone="warning">{t("register.noBranch")}</Alert> : (
              <>
                <Select name="branch" label={t("register.branch")} defaultValue={open.length === 1 ? open[0].id : ""}
                  options={[...(open.length === 1 ? [] : [{ value: "", label: t("register.pickBranch") }]), ...open.map((b) => ({ value: b.id, label: b.name }))]} />
                <TextInput name="name" label={t("register.name")} hint={t("register.nameHint")} maxLength={80} autoComplete="off" />
                <Actions>
                  <Button type="submit" variant="primary" icon="terminal" pending={pending}>{t("register.submit")}</Button>
                  {again ? <Button variant="ghost" onClick={() => { setAgain(false); setMsg(null); }}>{t("cancel")}</Button> : null}
                </Actions>
              </>
            )}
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
          {msg ? <Alert tone="error">{msg}</Alert> : null}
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
              <Actions>
                <Button variant="primary" onClick={() => { setMsg(null); setAgain(true); }}>{t("revoked.registerAgain")}</Button>
              </Actions>
            </>
          ) : null}
        </Stack>
      </Card>
      {state.kind !== "revoked" ? pinHint : null}
    </Stack>
  );
}
