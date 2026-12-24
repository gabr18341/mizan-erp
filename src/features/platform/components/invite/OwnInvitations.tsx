"use client";

import { useTranslations } from "next-intl";
import { Fragment, useCallback, useEffect, useRef, useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { AuthLoader } from "@/components/Loaders";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { leaveByDocument } from "@/lib/actions/two-step";
import { browserAuth } from "@/lib/auth/browser-auth";
import { dropCodeSent } from "@/lib/auth/invite-code";
import { twoStepAuth } from "@/lib/auth/two-step-auth";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import type { OwnInvitations as Own } from "@/types/platform";
import { acceptInvitationAction, myInvitationsAction } from "../../actions";
import { inviteSignupSchema } from "../../schemas";
import { Challenge } from "../TwoStep";
import { joinedHref } from "./invite-steps";
import { InviteFailed, InviteSheet, useRefusalFocus } from "./InviteScreens";
import { NameAndPassword } from "./NameAndPassword";

/**
 * The open invitations of the signed-in person's own confirmed e-mail (T010, my_invitations): offered before anybody of no company is asked to make one, and on /invite
 * when the address holds no invitation. The company that invites him is the main way, joined with one button; `otherwise` (making his own) the lesser.
 * An account without a password (its mailbox was proved by a code, or an unproved password was dropped) chooses one here first, whichever way he takes.
 */
type Said = { error?: string | null; fields?: Record<string, string | undefined> };

export function OwnInvitations({ own: given, otherwise, none }: { /** null: not read yet, or it could not be */ own: Own | null; otherwise?: ReactNode; /** what stands here when he has none */ none?: ReactNode }) {
  const t = useTranslations("invite.own");
  const j = useTranslations("invite.join");
  const { message, fieldErrors, network } = useErrorMessages();
  const [own, setOwn] = useState(given);
  const [failed, setFailed] = useState<string | null>(null);
  const [nobody, setNobody] = useState(false);
  const [factorId, setFactorId] = useState<string | null>(null);
  const [leaving, setLeaving] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [said, setSaid] = useState<Said>({});

  const read = useCallback(async (): Promise<Own | null> => {
    const res = await myInvitationsAction().catch(() => undefined);
    if (res?.ok) { setFailed(null); setFactorId(null); setOwn(res.data); return res.data; }
    if (res?.code === "NOT_AUTHENTICATED") { setNobody(true); return null; }
    if (res?.code === "MFA_REQUIRED") {
      const st = await twoStepAuth.twoStepStatus().catch(() => undefined);
      if (st?.ok && st.data.factorId) { setFactorId(st.data.factorId); return null; }
    }
    setFailed((res && message(res)) ?? network);
    return null;
  }, [message, network]);

  const started = useRef(given !== null);
  useEffect(() => {
    if (started.current) return;
    started.current = true;
    void read();
  }, [read]);

  const stop = (next: Said) => { setSaid(next); setBusy(null); };
  const words = (res: ActionResult<unknown> | undefined): Said => {
    if (!res) return { error: network };
    const fields = fieldErrors(res);
    return { error: Object.keys(fields).length ? null : message(res), fields };
  };

  async function submit(way: string, data: FormData) {
    setBusy(way);
    setSaid({});
    if (own && !own.hasPassword) {
      const parsed = inviteSignupSchema.safeParse({ name: String(data.get("name") ?? ""), password: String(data.get("password") ?? "") });
      if (!parsed.success) return stop(words(validationFailed(parsed.error)));
      const now = await read(); // a password chosen meanwhile, in another place, stays
      if (!now) return setBusy(null);
      if (!now.hasPassword) {
        const res = await browserAuth.settlePassword(parsed.data.password, parsed.data.name).catch(() => undefined);
        if (!res?.ok) return stop(words(res));
        setOwn({ ...now, hasPassword: true, name: parsed.data.name });
      }
    }
    if (way === "own") { setBusy(null); return setLeaving(true); }
    const res = await acceptInvitationAction({ memberId: way }).catch(() => undefined);
    if (res?.ok) {
      dropCodeSent();
      return leaveByDocument(joinedHref(res.data as { company_id: string; branch_id?: string | null }), window.location);
    }
    // cancelled or past its end while the page stood open: the list says what is left
    if (res?.code === "NOT_FOUND" && await read()) return stop({ error: t("gone") });
    stop(words(res));
  }

  const box = useRefusalFocus({ pending: busy !== null, ...said });
  const Frame = otherwise ? Card : Fragment;
  if (nobody || (own && own.invitations.length === 0 && own.hasPassword && !said.error)) return otherwise ?? none ?? null;
  if (leaving && otherwise) return otherwise;
  if (failed && !own) return <Frame><InviteFailed error={failed} onRetry={() => { setFailed(null); void read(); }} /></Frame>;
  if (factorId) return <Frame><Challenge factorId={factorId} onDone={() => void read()} /></Frame>;
  if (!own) return <AuthLoader />;

  const [first, ...more] = own.invitations;
  const many = more.length > 0;
  const joinButton = (id: string, company: string) => (
    <Button variant="primary" type="submit" name="way" value={id} block pending={busy === id} pendingLabel={j("pending")} disabled={busy !== null}>
      {many ? t.rich("joinOne", { company: () => <bdi>{company}</bdi> }) : j("submit")}
    </Button>
  );
  return (
    <Frame>
      <Stack ref={box} data-testid="own-invitations">
        {many || !first ? <Heading level="page">{t(first ? "many" : "setPassword")}</Heading> : null}
        <Form gap={many ? "lg" : "md"} onSubmit={(e: FormEvent<HTMLFormElement>) => {
          e.preventDefault();
          const by = (e.nativeEvent as SubmitEvent).submitter;
          void submit((by instanceof HTMLButtonElement && by.value) || first?.memberId || "own", new FormData(e.currentTarget));
        }}>
          {first && !many ? <InviteSheet invite={first} /> : null}
          {said.error ? <Banner tone="error">{said.error}</Banner> : null}
          {own.hasPassword ? null : <><Text>{t("choosePassword")}</Text><NameAndPassword email={first?.invitedEmail ?? ""} name={own.name} fields={said.fields} /></>}
          {many ? own.invitations.map((i) => <Stack key={i.memberId}><InviteSheet invite={i} level={2} />{joinButton(i.memberId, i.companyName)}</Stack>) : first ? joinButton(first.memberId, first.companyName) : null}
          {otherwise ? (
            <Button variant={first ? "ghost" : "primary"} type="submit" name="way" value="own" block pending={busy === "own"} disabled={busy !== null}>{t(first ? "createInstead" : "continue")}</Button>
          ) : <Button variant="ghost" block href="/">{t("later")}</Button>}
        </Form>
      </Stack>
    </Frame>
  );
}
