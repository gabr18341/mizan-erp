import type { InAppPaper } from "@/lib/print/in-app";
import "server-only";
import { endDay } from "@/lib/date/dates";
import { nameKept, requestConflict, unlessMade } from "@/lib/actions/recorded";
import type { Recorded } from "@/lib/actions/recorded";
import type { Json } from "@/types/database";
import type { OtpType } from "@/lib/actions/auth-confirm";
import type { ActionResult } from "@/lib/actions/result";
import type { AdminMemberMatch, InvitePreview, InviteProgress, MemberEntry, OwnInvitations, ShellData, TerminalRow } from "@/types/platform";
import { fail, ok } from "@/lib/actions/result";
import { adminProbe, landingPath } from "@/lib/actions/landing";
import { renewalBanner, subscriptionState } from "@/features/billing/price-model";
import { mailedLinkOrigin } from "@/lib/app-origin";
import { mailConfigured, sendMail } from "@/lib/mail/resend";
import { closedHref, isClosed } from "@/lib/actions/closed-session";
import { buildInviteEmail } from "./invite-email";
import { platformRepo } from "./repository";
import type { PlatformRepo } from "./repository";
import type {
  AcceptInvitationInput,
  AcceptInviteInput,
  CompanyRefInput,
  PreviewInviteInput,
  AdminActivateInput,
  AdminExtendInput,
  AdminSuspendInput,
  AdminClearPinsInput,
  AdminFindMemberInput,
  ApproveTerminalInput,
  CreateCompanyInput,
  InviteMemberInput,
  FindTerminalInput,
  RegisterTerminalInput,
  RevokeTerminalInput,
  SetPinInput,
  ClearPosPinInput,
  SuspendMemberInput,
  UpdateMemberInput,
  ChangePinInput,
  CompanySettingsInput,
  CompanyProfileInput,
  CompanyLogoUploadInput,
  MemberRefInput,
  QuickButtonsInput,
  UpsertBranchInput,
  UpsertWarehouseInput,
} from "./schemas";

type Res = Promise<ActionResult<Json>>;
type InviteJson = { member_id: string; expires_at: string | null; expired: boolean; email_status?: InviteProgress["emailStatus"]; email_at?: string | null; opened_at?: string | null; code_at?: string | null; proved_at?: string | null; email_capped?: boolean };
type MemberJson = { member_id: string; accepted_at: string | null; first_seen_at: string | null; last_sign_in_at: string | null; name?: string | null };

/** The answer of member_invite_preview in the app's names; anything unexpected reads as a link that is not right. */
function invitePreviewOf(data: Json): InvitePreview {
  const d = (data ?? {}) as Record<string, unknown>;
  const s = (k: string) => (typeof d[k] === "string" ? (d[k] as string) : "");
  const own = d.company_id ? { companyId: s("company_id") } : {};
  switch (d.state) {
    case "expired": case "cancelled": case "replaced": return { state: d.state, companyName: s("company_name") };
    case "accepted": return { state: "accepted", companyName: s("company_name"), ...own };
    case "open":
      return { state: "open", companyName: s("company_name"), role: s("role"), invitedEmail: s("invited_email"), inviterName: s("inviter_name") || null,
        expiresAt: s("expires_at"), viewer: (s("viewer") || "none") as Extract<InvitePreview, { state: "open" }>["viewer"], ...own,
        ...(typeof d.has_password === "boolean" ? { hasPassword: d.has_password, name: s("name") || null, proved: d.proved === true, passwordFresh: d.password_fresh === true, passwordDropped: d.password_dropped === true } : {}) };
    default: return { state: "unknown" };
  }
}

/**
 * Platform service: input shaping (camelCase form fields -> RPC payloads) and coordination only.
 * No permission or business rules here; the RPCs authorize and validate. Inputs are already
 * zod-validated by the Action. The repository is injected for tests.
 */
const sameSet = (a: string[], b: string[]) => new Set([...a, ...b]).size === new Set(a).size && new Set(a).size === new Set(b).size;

export function makePlatformService(repo: PlatformRepo, send: typeof sendMail = sendMail, canMail: () => boolean = mailConfigured) {
  return {
    currentUserId: () => repo.currentUserId(),
    currentAccount: () => repo.currentAccount(),
    sessionLevel: () => repo.sessionLevel(),
    hasRecoverySession: (cookie: string | undefined) => repo.hasRecoverySession(cookie),

    // Sign-in, sign-up, resend and recovery are browser calls (src/lib/auth/browser-auth.ts); the server verifies links.
    confirmEmail: (tokenHash: string, type: OtpType): Res => repo.verifyOtp(tokenHash, type),
    signOut: (scope?: "local" | "global"): Res => repo.signOut(scope),

    // Reads for Server Components (TRD 08 section 1). Plain pass-through: the database decides what is visible.
    myCompanies: () => repo.myCompanies(),
    /**
     * Where "/" leads: signed out -> /login; a platform admin -> /admin (through /two-step below aal2; T005 Task 14, owner 2026-12-17);
     * otherwise no company yet -> /onboarding, else the first company. Both reads run together, so a member waits no longer.
     */
    /** T010: on to `next` for who is signed in, by way of /auth/closed when his session was closed elsewhere: the sign-in page would send him back and forth. */
    goOn: async (next: string): Promise<string> => ((await repo.sessionClosed()) ? closedHref(next) : next),
    sessionClosed: () => repo.sessionClosed(),
    sessionHere: () => repo.sessionHere(),
    forgetSession: () => repo.forgetSession(),
    homePath: async (): Promise<string> => {
      if (!(await repo.currentUserId())) return "/login";
      const [probe, companies] = await Promise.all([repo.platformAdminProbe(), repo.myCompanies()]);
      return landingPath({ admin: adminProbe(probe), firstCompanyId: companies[0]?.id ?? null });
    },
    shellData: async (companyId: string): Promise<ShellData | null> => {
      const data = await repo.shellData(companyId);
      if (!data) return null;
      const trialDaysLeft =
        data.company.status === "trial"
          ? Math.ceil((Date.parse(data.company.trialEndsAt) - Date.now()) / 86_400_000)
          : null;
      const subscription = subscriptionState({
        status: data.company.status, trialEndsAt: data.company.trialEndsAt, subscriptionEndsAt: data.company.subscriptionEndsAt ?? null,
      });
      const banner = renewalBanner(subscription);
      return { ...data, trialDaysLeft, renewal: banner ? { ...banner, days: Math.max(0, subscription.daysLeft) } : null };
    },
    /** The document behind a public share link (TRD 08 §4): pass-through, the token alone decides (no session is used). */
    publicDocument: (token: string) => repo.publicDocumentView(token),
    listBranches: (companyId: string) => repo.listBranches(companyId),
    companySettings: (companyId: string) => repo.companySettings(companyId),
    /** Unified printing: the company's letterhead (identity + signed logo) for a printed document or report. */
    printLetterhead: (companyId: string, branchId?: string | null) => repo.printLetterhead(companyId, branchId),
    printLogo: (companyId: string) => repo.printLogo(companyId),
    /** A document's paper for a signed-in member (document_view), printed inside the app; null = none for him. */
    documentView: (companyId: string, type: InAppPaper, id: string) => repo.documentView(companyId, type, id),
    logoPath: (companyId: string) => repo.logoPath(companyId),
    quickButtons: (companyId: string) => repo.quickButtons(companyId),
    setQuickButtons: (i: QuickButtonsInput): Res => repo.quickButtonsSet(i.companyId, i.branchId,
      i.buttons.map((b) => ({ item_id: b.itemId, ...(b.itemUnitId ? { item_unit_id: b.itemUnitId } : {}), ...(b.label ? { label: b.label } : {}) }))),
    updateCompanySettings: (i: CompanySettingsInput): Res => repo.companyUpdateSettings(i.companyId, i.settings as Json),
    /** M3 «بيانات الشركة»: the stored identity (the page's form) and whether taxes are on. */
    companyProfile: (companyId: string) => repo.companyProfile(companyId),
    /** M3: «أكمل بيانات شركتك» on the dashboard (taxes on, no tax number); false when it cannot be read (the notice is a hint). */
    companyProfileNotice: (companyId: string) => repo.companyProfileNotice(companyId),
    updateCompanyProfile: (i: CompanyProfileInput): Res => repo.companyProfileUpdate(i.companyId, i.profile as Json),
    /**
     * Task 6 «ارفع الشعار»: the file goes to company-logos under a new name (upsert:false), then company_update_settings points logo_path at it
     * (the RPC checks settings.manage and the path's shape). An upload whose save fails stays an orphan (append-only bucket, Open decision 5).
     */
    uploadCompanyLogo: async (i: CompanyLogoUploadInput): Promise<ActionResult<{ path: string }>> => {
      const up = await repo.uploadCompanyLogo(i.companyId, i.file);
      if (!up.ok) return up;
      const saved = await repo.companyUpdateSettings(i.companyId, { logo_path: up.data.path });
      if (!saved.ok) return saved;
      return ok({ path: up.data.path });
    },
    /** Task 6 «احذف الشعار»: logo_path null (the object stays in the bucket; the receipts print no logo). */
    removeCompanyLogo: async (companyId: string): Promise<ActionResult<null>> => {
      const saved = await repo.companyUpdateSettings(companyId, { logo_path: null });
      if (!saved.ok) return saved;
      return ok(null);
    },
    /** Task 6: the logo's bytes for the till's offline copy. */
    companyLogo: (path: string) => repo.downloadCompanyLogo(path),
    listWarehouses: (companyId: string, branchId?: string | null) => repo.listWarehouses(companyId, branchId),
    listMembers: (companyId: string) => repo.listMembers(companyId),
    listTerminals: (companyId: string) => repo.listTerminals(companyId),
    listPlans: () => repo.listPlans(),
    adminCompanies: (status?: string) => repo.adminCompanies(status ? { status } : {}),

    adminActivate: (i: AdminActivateInput): Res =>
      repo.adminSubscriptionActivate(i.companyId, i.planCode, i.months, i.paymentNote ?? ""),
    /** One request id, one extension. `endsAt`: the end he saw; another end now (another admin's extension) is said, and nothing is added. */
    async adminExtend(i: AdminExtendInput): Res {
      const res = await repo.adminSubscriptionExtend(i.companyId, { months: i.months, payment_note: i.paymentNote ?? "", expected_ends_at: i.endsAt, ...(i.requestId ? { request_id: i.requestId } : {}) });
      if (res.ok) return res;
      const d = (res.detail ?? {}) as { errors?: { field?: string; code?: string; ends_at?: string | null }[]; kept?: { subscription_ends_at?: string } };
      const moved = Array.isArray(d.errors) ? d.errors.find((x) => x.field === "expected_ends_at" && x.code === "changed") : undefined;
      if (!moved && !requestConflict(res)) return res;
      const now = moved ? moved.ends_at : d.kept?.subscription_ends_at;
      // `endsAt`: the whole moment, for the next press of a dialog whose company has left the list
      return fail("DUPLICATE", { field: "ends_at", endsAt: now ?? null, recorded: { id: i.companyId, label: now ? endDay(now) : "—", status: "extended" } satisfies Recorded });
    },
    adminSuspend: (i: AdminSuspendInput): Res => repo.adminCompanySuspend(i.companyId, i.reason),
    adminClearPins: (i: AdminClearPinsInput): Res => repo.adminMemberClearPins(i.companyId, i.memberId, i.reason),
    adminFindMember: async (i: AdminFindMemberInput): Promise<ActionResult<AdminMemberMatch[]>> => {
      const r = await repo.adminMemberFind(i.companyId, i.query);
      return r.ok ? ok(((r.data as { members?: AdminMemberMatch[] } | null)?.members) ?? []) : r;
    },

    async createCompany(i: CreateCompanyInput): Res {
      const res = await repo.onboardingCreateCompany({
        request_id: i.requestId,
        name: i.name,
        branch_name: i.branchName,
        activity_type: i.activityType,
        usd_rate: i.usdRate,
        tax_enabled: i.taxEnabled,
      });
      // the RPC gives back the company this request made whatever is sent now: made by an earlier press with other details, it is named
      if (!res.ok || (res.data as { replayed?: boolean } | null)?.replayed !== true) return res;
      const { company_id: id, branch_id: branch } = (res.data ?? {}) as { company_id?: string; branch_id?: string };
      const was = id && branch ? await repo.createdCompany(id, branch) : null;
      // not read = not known to be the same: no answer, and the same press again is answered by the same request
      if (!was) throw new Error("read failed: created company");
      const same = (was.name === i.name && was.branchName === i.branchName && was.activityType === (i.activityType ?? was.activityType)
        && was.usdRate === (i.usdRate ?? null) && was.taxEnabled === (i.taxEnabled ?? false));
      return same ? res : fail("DUPLICATE", { field: "request_id", recorded: { id: id!, label: was.name, status: "company" } satisfies Recorded });
    },

    async inviteMember(i: InviteMemberInput): Res {
      const was = i.earlier ? await repo.madeSince("company_members", i.companyId, i.earlier) : null;
      // the invite of this address, role and branches is there and nobody saw its link: a new link of it is what the same press asked for
      if (was?.of === i.role && i.earlier?.same && sameSet(await repo.memberBranches(i.companyId, was.id), i.branchIds)) return repo.memberInviteReissue(i.companyId, was.id);
      return unlessMade(i.earlier, async () => was, () => repo.memberInvite(i.companyId, i.email, i.role, i.branchIds), (x) => x.label?.toLowerCase() === i.email.trim().toLowerCase());
    },

    acceptInvite: (i: AcceptInviteInput): Res => repo.memberAcceptInvite(i.token),

    /**
     * T010: the e-mail of an invitation link just issued, with the inviter's session: sent, then its outcome is kept on the invite. It never throws
     * and never fails the invitation: a link stands without its e-mail, and the list says «the e-mail was not sent».
     */
    async mailInvite(companyId: string, issued: { member_id: string; invite_token: string; expires_at: string }, origin: string | null): Promise<{ sent: boolean; capped: boolean }> {
      const no = { sent: false, capped: false };
      try {
        const facts = await repo.inviteMailFacts(companyId, issued.member_id);
        if (!facts) return no;
        // counted before it is sent, whatever happens to the invitation meanwhile: the address has its limit of the day. A claim that is not granted sends nothing
        if (canMail()) {
          const claim = await repo.memberInviteMailClaim(companyId, issued.member_id, issued.expires_at);
          const c = claim.ok ? (claim.data as { send?: boolean; capped?: boolean } | null) : null;
          if (c?.send !== true) return { sent: false, capped: c?.capped === true };
        }
        const { email, ...said } = facts;
        const res = await send({ ...buildInviteEmail({ ...said, invitedEmail: email, expiresAt: issued.expires_at, origin: mailedLinkOrigin(origin), token: issued.invite_token }),
          to: [email], idempotencyKey: `member-invite/${issued.member_id}/${Date.parse(issued.expires_at)}`, what: "invitation email", ref: { member: issued.member_id } });
        await repo.memberInviteMailMark(companyId, issued.member_id, issued.expires_at, res.sent);
        return { sent: res.sent, capped: false };
      } catch {
        console.error("invitation email failed", { reason: "unexpected", member: issued.member_id });
        return no;
      }
    },

    /** T010: what the link says, and the account of this browser (to name it: «you are signed in as …»). Accepts nothing. */
    async previewInvite(i: PreviewInviteInput): Promise<ActionResult<{ preview: InvitePreview; account: string | null }>> {
      let [res, account] = await Promise.all([repo.memberInvitePreview(i.token, i.codeAsked), repo.currentAccount()]);
      if (!res.ok && isClosed(res)) {
        // the session of this browser was closed elsewhere: nothing here needs it. It goes, and the link is read as any visitor reads it
        await repo.forgetSession();
        [res, account] = [await repo.memberInvitePreview(i.token, i.codeAsked), null];
      }
      return res.ok ? ok({ preview: invitePreviewOf(res.data), account: account?.email ?? null }) : res;
    },

    /** T010: the open invitations of the signed-in person's own confirmed e-mail; a session without the second step answers MFA_REQUIRED. */
    async myInvitations(): Promise<ActionResult<OwnInvitations>> {
      if (!(await repo.currentUserId())) return fail("NOT_AUTHENTICATED"); // nobody to ask for: no request
      const res = await repo.myInvitations();
      if (!res.ok) return res;
      const d = (res.data ?? {}) as { invitations?: (Record<string, string | null> & { proved?: unknown })[]; has_password?: boolean; password_fresh?: boolean; password_dropped?: boolean; name?: string | null };
      return ok({ hasPassword: d.has_password !== false, passwordFresh: d.password_fresh === true, passwordDropped: d.password_dropped === true, name: d.name ?? null, invitations: (d.invitations ?? []).map((x) => ({ memberId: x.member_id ?? "", companyName: x.company_name ?? "",
        role: x.role ?? "", invitedEmail: x.invited_email ?? "", inviterName: x.inviter_name || null, inviterEmail: x.inviter_email || null, expiresAt: x.expires_at ?? "", proved: x.proved === true })) });
    },
    acceptInvitation: (i: AcceptInvitationInput): Res => repo.memberAcceptInvitation(i.memberId),

    /** T010: the first time a member who joined by an invitation opens the company. */
    firstSeen: (i: CompanyRefInput): Res => repo.memberFirstSeen(i.companyId),

    upsertBranch: async (i: UpsertBranchInput): Res =>
      nameKept(await repo.branchUpsert(i.companyId, {
        id: i.id,
        request_id: i.requestId,
        code: i.code,
        name_ar: i.nameAr,
        name_en: i.nameEn,
        address: i.address,
        city: i.city,
        phone: i.phone,
        is_active: i.isActive,
        max_discount_pct: i.maxDiscountPct === undefined ? undefined : i.maxDiscountPct === null ? null : Number(i.maxDiscountPct),
        // the RPC compares codes to the letter: KH and kh are two
      }), (id) => repo.recordedAs("branches", i.companyId, id), i.code, { unique: true, itself: (was) => was.label === i.code }),

    upsertWarehouse: async (i: UpsertWarehouseInput): Res =>
      nameKept(await repo.warehouseUpsert(i.companyId, {
        id: i.id,
        request_id: i.requestId,
        branch_id: i.branchId,
        code: i.code,
        name_ar: i.nameAr,
        name_en: i.nameEn,
        address: i.address,
        is_default_sales: i.isDefaultSales,
        is_active: i.isActive,
      }), (id) => repo.recordedAs("warehouses", i.companyId, id), i.code, { unique: true, itself: (was) => was.label === i.code }),

    updateMember: (i: UpdateMemberInput): Res =>
      repo.memberUpdate(i.companyId, i.memberId, {
        role: i.role,
        all_branches: i.allBranches,
        branch_ids: i.branchIds,
      }),

    suspendMember: (i: SuspendMemberInput): Res => repo.memberSuspend(i.companyId, i.memberId),

    setPin: (i: SetPinInput): Res => repo.memberSetPin(i.companyId, i.pin),

    clearPosPin: (i: ClearPosPinInput): Res => repo.memberClearPosPin(i.companyId, i.memberId),
    // nav round N4 item 7
    changePin: (i: ChangePinInput): Res => repo.memberChangePin(i.companyId, i.currentPin, i.newPin),
    clearPin: (i: MemberRefInput): Res => repo.memberClearPin(i.companyId, i.memberId),
    reissueInvite: (i: MemberRefInput): Res => repo.memberInviteReissue(i.companyId, i.memberId),
    cancelInvite: (i: MemberRefInput): Res => repo.memberInviteCancel(i.companyId, i.memberId),
    reactivateMember: (i: MemberRefInput): Res => repo.memberReactivate(i.companyId, i.memberId),
    reinstateTerminal: (i: RevokeTerminalInput): Res => repo.terminalReinstate(i.companyId, i.terminalId),
    /** my_pin_status: the signed-in member's own PINs; null when it cannot be read (the hints then stay as they were). */
    async myPinStatus(companyId: string): Promise<{ hasPosPin: boolean; hasApprovalPin: boolean; lockedUntil: string | null } | null> {
      const r = await repo.myPinStatus(companyId);
      if (!r.ok || !r.data || typeof r.data !== "object") return null;
      const d = r.data as { has_pos_pin?: unknown; has_approval_pin?: unknown; approval_pin_locked_until?: unknown };
      return { hasPosPin: d.has_pos_pin === true, hasApprovalPin: d.has_approval_pin === true,
        lockedUntil: typeof d.approval_pin_locked_until === "string" ? d.approval_pin_locked_until : null };
    },
    /** member_invites (members.manage): how far each invited person got, and when each member entered, by member id; empty when not readable. */
    async memberProgress(companyId: string): Promise<{ invites: Record<string, InviteProgress>; members: Record<string, MemberEntry> }> {
      const r = await repo.memberInvites(companyId);
      const d = (r.ok ? r.data : null) as { invites?: InviteJson[]; members?: MemberJson[] } | null;
      return {
        invites: Object.fromEntries((d?.invites ?? []).map((x) => [x.member_id, { expiresAt: x.expires_at, expired: x.expired === true,
          emailStatus: x.email_status ?? "none", emailAt: x.email_at ?? null, openedAt: x.opened_at ?? null, codeAt: x.code_at ?? null, provedAt: x.proved_at ?? null, capped: x.email_capped === true }])),
        members: Object.fromEntries((d?.members ?? []).map((x) => [x.member_id, { name: x.name ?? null, acceptedAt: x.accepted_at, firstSeenAt: x.first_seen_at, lastSignInAt: x.last_sign_in_at }])),
      };
    },

    /** A registration whose answer was lost: the terminal it created, if the member can read it (never the fingerprint back). */
    findTerminal: async (i: FindTerminalInput): Promise<ActionResult<TerminalRow | null>> => ok(await repo.terminalByFingerprint(i.companyId, i.fingerprint)),

    registerTerminal: (i: RegisterTerminalInput): Res =>
      repo.terminalRegister(i.companyId, i.branchId, i.fingerprint, i.name),

    revokeTerminal: (i: RevokeTerminalInput): Res => repo.terminalRevoke(i.companyId, i.terminalId),

    approveTerminal: (i: ApproveTerminalInput): Res =>
      repo.terminalApprove(i.companyId, i.terminalId),
  };
}

export type PlatformService = ReturnType<typeof makePlatformService>;

export const platformService = makePlatformService(platformRepo);
