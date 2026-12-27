import "server-only";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { createAnonClient } from "@/lib/supabase/anon";
import { authSilent, isClosed } from "@/lib/actions/closed-session";
import { leaveIfClosed, readFailed } from "@/lib/supabase/read-failed";
import { forgetSession } from "@/lib/supabase/forget-session";
import { createServerClient } from "@/lib/supabase/server";
import { madeSince, recordedAs, recordedUnder } from "@/lib/supabase/recorded";
import { recoveryGate } from "@/lib/actions/auth-recovery";
import { mapAuthError } from "@/lib/actions/auth-errors";
import type { OtpType } from "@/lib/actions/auth-confirm";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import type {
  AdminCompanyRow,
  BranchRow,
  CompanyStatus,
  CompanySummary,
  MemberRow,
  MemberStatus,
  PlanRow,
  ShellData,
  TerminalRow,
  TerminalStatus,
  WarehouseRow,
  QuickButton,
} from "@/types/platform";
import type { InAppPaper } from "@/lib/print/in-app";
import type { SharedDocument } from "@/types/share";
import { LOGO_BUCKET, logoExtension, logoUploadFailure } from "./logo";
import type { BranchSource, CompanyIdentitySource } from "@/lib/print/company";
import { PROFILE_FIELDS, profileIncomplete } from "./company-profile";
import type { ProfileField } from "./company-profile";
import type { LogoType } from "./logo";

/** The document an approval token is bound to: type, id (uuid) and an optional reason; no other key, 1 KB at most (TRD 03 §1). */
export type ApprovalContext = { type: string; id: string; reason?: string };

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

// Runs one RPC with the user's session client; RLS and in-RPC authorization apply.
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    leaveIfClosed(error);
    const mapped = toActionError({ ...error, status });
    // Never log details, hint or arguments: they can hold PINs, invite tokens or emails.
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  return ok(data ?? null);
}

// Reads go through the user's session client, so RLS decides which rows exist for them.
// A failed read throws a generic error (the route's error boundary shows it); nothing sensitive is logged.
/** A paper waits this long for its logo's link: storage that does not answer never holds a document back. */
const LOGO_SIGN_MS = 2500;

/** A logo as a signed link for a printed paper (1 hour); null when there is none, storage refuses it, or does not answer in time. */
async function signedLogo(db: Awaited<ReturnType<typeof createServerClient>>, path: string | null): Promise<string | null> {
  if (!path) return null;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<null>((r) => { timer = setTimeout(() => r(null), LOGO_SIGN_MS); });
  const signed = await Promise.race([db.storage.from(LOGO_BUCKET).createSignedUrl(path, 3600).catch(() => null), late]);
  clearTimeout(timer);
  if (!signed?.data) console.error("sign failed", { what: "print logo" });
  return signed?.data?.signedUrl ?? null;
}

/** One function per platform RPC (TRD 03 §3), same name in camelCase. */
export const platformRepo = {
  recordedUnder,
  madeSince,
  recordedAs,
  /** Verified user id of the current session (JWT checked via getClaims), or null. */
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  /** T010: has the session of this browser been closed elsewhere, though its token still reads well? (one small read; any other answer is «no») */
  async sessionClosed(): Promise<boolean> {
    const { error } = await (await createServerClient()).from("companies").select("id").limit(1);
    return isClosed(error);
  },
  /** T010: what this browser holds: a session that lives, none or one that is over, or nobody can say (Supabase Auth does not answer): then nothing is cleared. */
  async sessionHere(): Promise<"live" | "over" | "unknown"> {
    const { data, error } = await (await createServerClient()).auth.getClaims();
    if (data?.claims.sub) return (await platformRepo.sessionClosed()) ? "over" : "live";
    return authSilent(error) ? "unknown" : "over";
  },
  forgetSession,

  /**
   * The signed-in account (verified claims): id and email, or null when signed out. The invite page shows the email, because an invite
   * opened in a browser signed in to another account (the owner's own, for one) is refused NOT_FOUND by member_accept_invite.
   */
  async currentAccount(): Promise<{ id: string; email: string | null } | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    if (error || !data?.claims.sub) return null;
    const email = data.claims.email;
    return { id: data.claims.sub, email: typeof email === "string" && email ? email : null };
  },

  /** The session's assurance level from the server-validated claims (T005 Task 13b): aal2 after the second step, null when signed out. */
  async sessionLevel(): Promise<"aal1" | "aal2" | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    if (error || !data?.claims.sub) return null;
    return data.claims.aal === "aal2" ? "aal2" : "aal1";
  },

  /**
   * True only for a fresh session made by verifying a recovery link: the otp/recovery `amr` (server-validated getClaims)
   * plus the `mz_recovery` cookie value (passed by the page) bound to this session's `session_id`. See auth-recovery.ts.
   */
  async hasRecoverySession(cookie: string | undefined): Promise<boolean> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    if (error || !data) return false;
    return recoveryGate({
      amr: data.claims.amr,
      sessionId: data.claims.session_id,
      cookie,
      nowSeconds: Math.floor(Date.now() / 1000),
    });
  },

  /**
   * T005 Task 14: is the CALLER a platform admin? Asks admin_subscription_requests for one row: the RPC answers about auth.uid() only
   * (INSUFFICIENT_PERMISSION for anyone else, MFA_REQUIRED for an admin below aal2, rows at aal2). No argument names another user, so it
   * cannot tell anything about anyone but the caller. Only the outcome is used (src/lib/actions/landing.ts).
   */
  platformAdminProbe: () =>
    call((db) => db.rpc("admin_subscription_requests", { p_filters: { limit: 1 } })),

  onboardingCreateCompany: (payload: Json) =>
    call((db) => db.rpc("onboarding_create_company", { p_payload: payload })),

  /** The details a company was made with (onboarding), as they are stored. */
  async createdCompany(companyId: string, branchId: string): Promise<{ name: string; branchName: string; activityType: string; usdRate: number | null; taxEnabled: boolean } | null> {
    const db = await createServerClient();
    const [co, branch] = await Promise.all([
      db.from("companies").select("name,activity_type,settings").eq("id", companyId).maybeSingle(),
      db.from("branches").select("name_ar").eq("company_id", companyId).eq("id", branchId).maybeSingle(),
    ]);
    if (co.error) readFailed("created company", co.error);
    if (branch.error) readFailed("created company branch", branch.error);
    if (!co.data || !branch.data) return null;
    const s = (co.data.settings ?? {}) as { onboarding_usd_rate?: number; tax_enabled?: boolean };
    return { name: co.data.name, branchName: branch.data.name_ar, activityType: co.data.activity_type, usdRate: s.onboarding_usd_rate === undefined ? null : Number(s.onboarding_usd_rate), taxEnabled: s.tax_enabled === true };
  },

  companyUpdateSettings: (companyId: string, settings: Json) =>
    call((db) =>
      db.rpc("company_update_settings", { p_company_id: companyId, p_settings: settings }),
    ),

  companyProfileUpdate: (companyId: string, profile: Json) =>
    call((db) => db.rpc("company_profile_update", { p_company_id: companyId, p_profile: profile })),

  /**
   * M3 «بيانات الشركة»: the company's legal identity as stored (the nine columns of migration 20270121000003) and whether taxes are on
   * (settings.tax_enabled), read with the member's session (companies_select: any active member).
   */
  async companyProfile(companyId: string): Promise<{ profile: Record<ProfileField, string | null>; taxEnabled: boolean }> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("legal_name,name_en,tax_number,commercial_registration,address,city,country,phone,email,tax_enabled:settings->tax_enabled").eq("id", companyId).maybeSingle();
    if (error) readFailed("company profile", error);
    const row: Partial<Record<ProfileField | "tax_enabled", unknown>> = data ?? {};
    const profile = Object.fromEntries(PROFILE_FIELDS.map((f) => [f, typeof row[f] === "string" ? (row[f] as string) : null])) as Record<ProfileField, string | null>;
    return { profile, taxEnabled: row.tax_enabled === true };
  },

  /**
   * M3: «أكمل بيانات شركتك» (taxes on, no tax number). A hint on the dashboard: a failed read (or a database without the columns yet)
   * logs and answers false, never an error page.
   */
  async companyProfileNotice(companyId: string): Promise<boolean> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("tax_number,tax_enabled:settings->tax_enabled").eq("id", companyId).maybeSingle();
    if (error) {
      console.error("read failed", { what: "company profile notice", code: error.code });
      return false;
    }
    return profileIncomplete(data as { tax_enabled?: unknown; tax_number?: unknown } | null);
  },

  /**
   * The settings the company settings page edits (companies.settings; nav round N4 item 5), as stored, and the logo (Task 6: companies.logo_path
   * with a 5-minute signed link for the preview, signed with the member's session; url null = the object cannot be read now).
   */
  async companySettings(companyId: string): Promise<{ whatsappTemplate: unknown; scaleBarcode: unknown; receipt: unknown; invoiceFooter: unknown; printBankAccounts: unknown; logo: { path: string; url: string | null } | null }> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("settings,logo_path").eq("id", companyId).maybeSingle();
    if (error) readFailed("company settings", error);
    const st = (data?.settings ?? {}) as Record<string, unknown>;
    let logo: { path: string; url: string | null } | null = null;
    if (data?.logo_path) {
      const signed = await db.storage.from(LOGO_BUCKET).createSignedUrl(data.logo_path, 300);
      if (signed.error) console.error("sign failed", { what: "company logo" });
      logo = { path: data.logo_path, url: signed.data?.signedUrl ?? null };
    }
    return { whatsappTemplate: st.whatsapp_template ?? null, scaleBarcode: st.scale_barcode ?? null, receipt: st.receipt ?? null,
      invoiceFooter: st.invoice_footer ?? null, printBankAccounts: st.print_bank_accounts ?? null, logo };
  },

  /**
   * Unified printing: the letterhead of the company's printed documents, read with the member's session: its name and legal identity
   * (M3, as the companies row holds it now) and its logo as a signed link (1 hour: a page left open still prints it; null when none was
   * uploaded, the object cannot be read now, or storage does not answer in LOGO_SIGN_MS: the letterhead then prints the name alone).
   * `branchId`: the branch that issued the document, as its share link shows it (its address with its city, its phone); null when the member does
   * not see that branch.
   */
  async printLetterhead(companyId: string, branchId?: string | null): Promise<{ company: CompanyIdentitySource; logo: string | null; branch: BranchSource }> {
    const db = await createServerClient();
    const [{ data, error }, branch] = await Promise.all([
      db.from("companies").select("name,legal_name,name_en,tax_number,commercial_registration,address,city,country,phone,email,logo_path").eq("id", companyId).maybeSingle(),
      branchId ? db.from("branches").select("name_ar,name_en,address,city,phone").eq("company_id", companyId).eq("id", branchId).maybeSingle() : null,
    ]);
    if (error) readFailed("print letterhead", error);
    const { logo_path: path, ...company } = data ?? { name: "", logo_path: null };
    if (branch?.error) readFailed("print letterhead branch", branch.error);
    return { company: company as CompanyIdentitySource, logo: await signedLogo(db, path), branch: branch?.data ?? null };
  },

  /** The logo alone, for a paper whose seller comes with the document (document_view); null as in printLetterhead, also when its row is unread. */
  async printLogo(companyId: string): Promise<string | null> {
    return signedLogo(await createServerClient(), await platformRepo.logoPath(companyId));
  },

  /** Where the company's logo is (the Z of the shifts page downloads it when it prints); null = none, or not readable now: it prints without. */
  async logoPath(companyId: string): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("logo_path").eq("id", companyId).maybeSingle();
    if (error) console.error("read failed", { what: "logo path", code: error.code });
    return data?.logo_path ?? null;
  },

  /**
   * Task 6: stores a logo file as <company>/logo/<new uuid>.<ext> in company-logos with the member's session (the insert policy checks
   * settings.manage). upsert:false: every upload is a new object (no update policy; the old one stays). Returns the path.
   */
  async uploadCompanyLogo(companyId: string, file: File): Promise<ActionResult<{ path: string }>> {
    const db = await createServerClient();
    const path = `${companyId}/logo/${crypto.randomUUID()}.${logoExtension(file.type as LogoType)}`;
    const { error } = await db.storage.from(LOGO_BUCKET).upload(path, file, { contentType: file.type, upsert: false });
    if (error) {
      const why = logoUploadFailure(error as { message?: string; status?: number | string; statusCode?: number | string });
      if (why.code === "UNKNOWN") console.error("upload failed", { what: "company logo" });
      return fail(why.code, why.detail);
    }
    return ok({ path });
  },

  /** Task 6: the logo's bytes for the till (download with the member's session; company_logos_select: an active member of the company). */
  async downloadCompanyLogo(path: string): Promise<ActionResult<{ type: string; base64: string }>> {
    const db = await createServerClient();
    const { data, error } = await db.storage.from(LOGO_BUCKET).download(path);
    if (error || !data) return fail("NOT_FOUND");
    const bytes = Buffer.from(await data.arrayBuffer());
    return ok({ type: data.type, base64: bytes.toString("base64") });
  },

  /** The quick buttons of every branch the reader covers, in order (RLS: pos.use at the branch). */
  async quickButtons(companyId: string): Promise<Record<string, QuickButton[]>> {
    const db = await createServerClient();
    const { data, error } = await db.from("pos_quick_buttons")
      .select("branch_id,item_id,item_unit_id,label,position,items(code,name_ar,is_active,item_units!item_units_company_id_item_id_fkey(id,units(name_ar)))")
      .eq("company_id", companyId).not("branch_id", "is", null).order("position");
    if (error) readFailed("quick buttons", error);
    const out: Record<string, QuickButton[]> = {};
    for (const q of data ?? []) {
      const item = q.items as { code: string; name_ar: string; is_active: boolean; item_units: { id: string; units: { name_ar: string } | null }[] | null } | null;
      (out[q.branch_id as string] ??= []).push({ itemId: q.item_id, itemUnitId: q.item_unit_id, label: q.label, code: item?.code ?? "", name: item?.name_ar ?? "",
        itemActive: item?.is_active ?? false, units: (item?.item_units ?? []).map((u) => ({ id: u.id, name: u.units?.name_ar ?? "" })) });
    }
    return out;
  },
  /** pos_quick_buttons_set: replaces the branch's list (position = index; max 30). */
  quickButtonsSet: (companyId: string, branchId: string, buttons: Json) =>
    call((db) => db.rpc("pos_quick_buttons_set", { p_company_id: companyId, p_branch_id: branchId, p_buttons: buttons })),

  branchUpsert: (companyId: string, branch: Json) =>
    call((db) => db.rpc("branch_upsert", { p_company_id: companyId, p_branch: branch })),

  warehouseUpsert: (companyId: string, warehouse: Json) =>
    call((db) =>
      db.rpc("warehouse_upsert", { p_company_id: companyId, p_warehouse: warehouse }),
    ),

  memberInvite: (companyId: string, email: string, role: string, branchIds: string[]) =>
    call((db) =>
      db.rpc("member_invite", {
        p_company_id: companyId,
        p_email: email,
        p_role: role,
        p_branch_ids: branchIds,
      }),
    ),

  memberAcceptInvite: (token: string) =>
    call((db) => db.rpc("member_accept_invite", { p_token: token })),

  // T010. The token goes in the body of the call only; `call` never logs arguments.
  /** `codeAsked`: the page has just asked for a code for this link: a step the inviter is shown. */
  memberInvitePreview: (token: string, codeAsked = false) => call((db) => db.rpc("member_invite_preview", { p_token: token, ...(codeAsked ? { p_code_asked: true } : {}) })),
  /** «I am about to send it»: counted for the address from now on. send: false = nothing may be sent. */
  memberInviteMailClaim: (companyId: string, memberId: string, expiresAt: string) =>
    call((db) => db.rpc("member_invite_mail_mark", { p_company_id: companyId, p_member_id: memberId, p_expires_at: expiresAt })),
  memberInviteMailMark: (companyId: string, memberId: string, expiresAt: string, sent: boolean) =>
    call((db) => db.rpc("member_invite_mail_mark", { p_company_id: companyId, p_member_id: memberId, p_expires_at: expiresAt, p_sent: sent })),
  myInvitations: () => call((db) => db.rpc("my_invitations")),
  memberAcceptInvitation: (memberId: string) => call((db) => db.rpc("member_accept_invitation", { p_member_id: memberId })),
  memberFirstSeen: (companyId: string) => call((db) => db.rpc("member_first_seen", { p_company_id: companyId })),

  /** What the invitation e-mail says besides its link, read with the inviter's session; null when the invite is not readable (any more). */
  async inviteMailFacts(companyId: string, memberId: string): Promise<{ email: string; role: string; companyName: string; lang: "ar" | "en"; inviterName: string | null; inviterEmail: string | null } | null> {
    const db = await createServerClient();
    const me = await platformRepo.currentAccount();
    if (!me) return null;
    const [member, company, profile] = await Promise.all([
      db.from("company_members").select("invited_email,role").eq("company_id", companyId).eq("id", memberId).eq("status", "invited").maybeSingle(),
      db.from("companies").select("name,print_lang:settings->print_lang").eq("id", companyId).maybeSingle(),
      db.from("profiles").select("full_name").eq("user_id", me.id).maybeSingle(),
    ]);
    if (member.error || company.error) console.error("read failed", { what: "invite mail", code: (member.error ?? company.error)?.code });
    if (!member.data?.invited_email || !company.data) return null;
    return { email: member.data.invited_email, role: member.data.role, companyName: company.data.name,
      lang: (company.data as { print_lang?: unknown }).print_lang === "en" ? "en" : "ar", inviterName: profile.data?.full_name?.trim() || null, inviterEmail: me.email };
  },

  // a member forgot their POS PIN: members.manage clears it (never sets or reads one); the member then sets a new one
  memberClearPosPin: (companyId: string, memberId: string) =>
    call((db) => db.rpc("member_clear_pos_pin", { p_company_id: companyId, p_member_id: memberId })),

  memberSetPin: (companyId: string, pin: string) =>
    call((db) => db.rpc("member_set_pin", { p_company_id: companyId, p_pin: pin })),

  memberUpdate: (companyId: string, memberId: string, patch: Json) =>
    call((db) =>
      db.rpc("member_update", {
        p_company_id: companyId,
        p_member_id: memberId,
        p_patch: patch,
      }),
    ),

  // nav round N4 item 7: the PIN change rule, the owner's clear, my PIN status, invites and reactivation (N5 contracts)
  // p_new_pin null clears the PIN (the generated type has no null for a plpgsql argument; JSON null reaches it as SQL null)
  memberChangePin: (companyId: string, currentPin: string, newPin: string | null) =>
    call((db) => db.rpc("member_change_pin", { p_company_id: companyId, p_current_pin: currentPin, p_new_pin: newPin as string })),
  memberClearPin: (companyId: string, memberId: string) =>
    call((db) => db.rpc("member_clear_pin", { p_company_id: companyId, p_member_id: memberId })),
  myPinStatus: (companyId: string) => call((db) => db.rpc("my_pin_status", { p_company_id: companyId })),
  memberInvites: (companyId: string) => call((db) => db.rpc("member_invites", { p_company_id: companyId })),
  memberInviteReissue: (companyId: string, memberId: string) =>
    call((db) => db.rpc("member_invite_reissue", { p_company_id: companyId, p_member_id: memberId })),
  memberInviteCancel: (companyId: string, memberId: string) =>
    call((db) => db.rpc("member_invite_cancel", { p_company_id: companyId, p_member_id: memberId })),
  memberReactivate: (companyId: string, memberId: string) =>
    call((db) => db.rpc("member_reactivate", { p_company_id: companyId, p_member_id: memberId })),
  terminalReinstate: (companyId: string, terminalId: string) =>
    call((db) => db.rpc("terminal_reinstate", { p_company_id: companyId, p_terminal_id: terminalId })),

  memberSuspend: (companyId: string, memberId: string) =>
    call((db) => db.rpc("member_suspend", { p_company_id: companyId, p_member_id: memberId })),

  roleOverrideSet: (companyId: string, role: string, permission: string, granted: boolean) =>
    call((db) =>
      db.rpc("role_override_set", {
        p_company_id: companyId,
        p_role: role,
        p_permission: permission,
        p_granted: granted,
      }),
    ),

  terminalRegister: (companyId: string, branchId: string, fingerprint: string, name: string) =>
    call((db) =>
      db.rpc("terminal_register", {
        p_company_id: companyId,
        p_branch_id: branchId,
        p_fingerprint: fingerprint,
        p_name: name,
      }),
    ),

  terminalApprove: (companyId: string, terminalId: string) =>
    call((db) =>
      db.rpc("terminal_approve", { p_company_id: companyId, p_terminal_id: terminalId }),
    ),

  terminalRevoke: (companyId: string, terminalId: string) =>
    call((db) =>
      db.rpc("terminal_revoke", { p_company_id: companyId, p_terminal_id: terminalId }),
    ),

  adminCompanyList: (filters: Json = {}) =>
    call((db) => db.rpc("admin_company_list", { p_filters: filters })),

  adminSubscriptionActivate: (
    companyId: string,
    planCode: string,
    months: number,
    paymentNote: string,
  ) =>
    call((db) =>
      db.rpc("admin_subscription_activate", {
        p_company_id: companyId,
        p_plan_code: planCode,
        p_months: months,
        p_payment_note: paymentNote,
      }),
    ),

  adminSubscriptionExtend: (companyId: string, extension: Json) =>
    call((db) => db.rpc("admin_subscription_extend_v2", { p_company_id: companyId, p_extension: extension })),

  adminCompanySuspend: (companyId: string, reason: string) =>
    call((db) =>
      db.rpc("admin_company_suspend", { p_company_id: companyId, p_reason: reason }),
    ),

  /** Platform admins only (fix round 1, I4): one exact e-mail or phone -> the matching members of the company; an audited read. */
  adminMemberFind: (companyId: string, query: string) =>
    call((db) => db.rpc("admin_member_find", { p_company_id: companyId, p_query: query })),

  /** Platform admins only (T005 task 2): clears a member's approval PIN and POS PIN; audited as support_pin_clear with the reason. */
  adminMemberClearPins: (companyId: string, memberId: string, reason: string) =>
    call((db) =>
      db.rpc("admin_member_clear_pins", { p_company_id: companyId, p_member_id: memberId, p_reason: reason }),
    ),

  approvalRequest: (
    companyId: string,
    approverMemberId: string,
    pin: string,
    permission: string,
  ) =>
    call((db) =>
      db.rpc("approval_request", {
        p_company_id: companyId,
        p_approver_member_id: approverMemberId,
        p_pin: pin,
        p_permission: permission,
      }),
    ),

  /**
   * Issues an approval token BOUND to one document (Task AP, TRD 03 §1): the consumer RPC accepts it only for the same
   * context, e.g. a shortage approval of a stock transfer is { type: "stock_transfer", id: <transfer id>, reason: "transfer_shortage" }.
   * Every new consumer must use this; approvalRequest above (no context) is legacy. No caller uses either yet (Task 9 builds the UI).
   */
  approvalRequestV2: (
    companyId: string,
    approverMemberId: string,
    pin: string,
    permission: string,
    context: ApprovalContext,
  ) =>
    call((db) =>
      db.rpc("approval_request_v2", {
        p_company_id: companyId,
        p_approver_member_id: approverMemberId,
        p_pin: pin,
        p_permission: permission,
        p_context: context,
      }),
    ),

  auditLogList: (companyId: string, filters: Json = {}) =>
    call((db) => db.rpc("audit_log_list", { p_company_id: companyId, p_filters: filters })),

  // ------------------------------------------------------------------ auth (session cookies)
  // Sign-in, sign-up, resend and recovery run in the browser (src/lib/auth/browser-auth.ts) so Supabase rate-limits
  // per end-user IP. The server only verifies emailed links (cookies are set here) and signs out.

  /**
   * Verifies the token hash of an emailed link (/auth/confirm); on success the session cookies are set.
   * Returns the new session's `session_id` (from getClaims) so the route can bind the recovery cookie to it.
   */
  async verifyOtp(tokenHash: string, type: OtpType): Promise<ActionResult<Json>> {
    const db = await createServerClient();
    const { error } = await db.auth.verifyOtp({ token_hash: tokenHash, type });
    if (error) return mapAuthError(error);
    const { data } = await db.auth.getClaims();
    return ok({ sessionId: data?.claims.session_id ?? null });
  },

  /**
   * This device only (T010). Supabase's own default closes every session of the account: signing out of a phone then closed the laptop, and a till in the middle of
   * its sales. What must close the others says so itself: «sign out of all devices» (`global`), a new password (browser-auth.ts), and joining by an invitation.
   * On a session that is over Supabase Auth closes nothing and auth-js hides the refusal: «all devices» asks first, and does not say done when nothing was.
   */
  async signOut(scope: "local" | "global" = "local"): Promise<ActionResult<Json>> {
    if (scope === "global") {
      // his cookies stay: an action that writes them draws the page anew, and the sentence that tells him what to do would go with the dialog
      const { error } = await (await createServerClient({ keep: true })).auth.getUser();
      if (error) return authSilent(error) ? fail(toActionError(error).code) : fail("NOT_AUTHENTICATED");
    }
    const db = await createServerClient();
    const { error } = await db.auth.signOut({ scope });
    return error ? fail(toActionError(error).code) : ok(null);
  },

  // ------------------------------------------------------------------ reads (tables under RLS)
  async myCompanies(): Promise<CompanySummary[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("companies").select("id,name,status").order("created_at");
    if (error) readFailed("companies", error);
    return (data ?? []).map((c) => ({ id: c.id, name: c.name, status: c.status as CompanyStatus }));
  },

  /** Company, caller's membership, permission hints and visible branches; null when the caller is not an active member. */
  async shellData(companyId: string): Promise<Omit<ShellData, "trialDaysLeft"> | null> {
    const userId = await platformRepo.currentUserId();
    if (!userId) return null;
    const db = await createServerClient();
    const [company, member, companies, branches] = await Promise.all([
      db.from("companies").select("id,name,status,trial_ends_at,subscription_ends_at").eq("id", companyId).maybeSingle(),
      db.from("company_members").select("role,all_branches").eq("company_id", companyId)
        .eq("user_id", userId).eq("status", "active").maybeSingle(),
      platformRepo.myCompanies(),
      db.from("branches").select("id,code,name_ar,name_en,is_active,created_at").eq("company_id", companyId).order("code"),
    ]);
    if (company.error) readFailed("company", company.error);
    if (member.error) readFailed("member", member.error);
    if (branches.error) readFailed("branches", branches.error);
    if (!company.data || !member.data) return null;
    // The caller's EFFECTIVE permissions (role defaults with the company's overrides, migration 12): the one place the menus,
    // buttons and routes take their hints from. company_role_overrides itself is readable only with settings.manage.
    // If they cannot be read (a timeout, a refused call), the shell still opens: no hint at all (the most restrictive menu) and a
    // visible notice, never an error page; the RPCs authorize every call either way (I3).
    const perms = await db.rpc("my_effective_permissions", { p_company_id: companyId });
    if (perms.error) console.error("read failed", { what: "permissions", code: perms.error.code });
    const keys = perms.error ? [] : (perms.data as { permissions?: unknown } | null)?.permissions;
    const firstVisit = !perms.error && (perms.data as { first_visit?: unknown } | null)?.first_visit === true;
    const has = new Set(Array.isArray(keys) ? keys.filter((k): k is string => typeof k === "string") : []);
    return {
      userId,
      company: {
        id: company.data.id,
        name: company.data.name,
        status: company.data.status as CompanyStatus,
        trialEndsAt: company.data.trial_ends_at,
        subscriptionEndsAt: company.data.subscription_ends_at,
      },
      companies,
      role: member.data.role,
      allBranches: member.data.all_branches,
      branches: (branches.data ?? []).map((b) => ({
        id: b.id, code: b.code, nameAr: b.name_ar, nameEn: b.name_en, isActive: b.is_active, createdAt: b.created_at,
      })),
      can: {
        settings: has.has("settings.manage"),
        members: has.has("members.manage"),
        terminals: has.has("terminals.manage"),
        posUse: has.has("pos.use"),
        posSyncResolve: has.has("pos.sync.resolve"),
        auditView: has.has("audit.view"),
        discountApprove: has.has("sales.discount.approve"),
        creditOverride: has.has("sales.credit.override"),
        priceOverride: has.has("pos.price.override"),
        accounts: has.has("accounting.accounts.manage"),
        journal: has.has("accounting.journal.post"),
        periods: has.has("accounting.period.close"),
        accountingSettings: has.has("accounting.settings.manage"),
        opening: has.has("accounting.opening"),
        vouchers: has.has("cash.vouchers.post"),
        expense: has.has("cash.expense.post"),
        rates: has.has("rates.manage"),
        reports: has.has("reports.profit.view"),
        inventory: [...has].some((p) => p.startsWith("inventory.")) || has.has("pos.use"),
        itemsManage: has.has("inventory.items.manage"),
        pricesManage: has.has("inventory.prices.manage"),
        costView: has.has("inventory.cost.view"),
        stockTransfer: has.has("inventory.transfer"),
        stockCount: has.has("inventory.count"),
        stockCountPost: has.has("inventory.count.post"),
        stockAdjust: has.has("inventory.adjust"),
        stockOpening: has.has("inventory.opening"),
        stockVoucher: has.has("inventory.voucher"),
        stockVoucherPost: has.has("inventory.voucher.post"),
        deliveryPost: has.has("inventory.delivery.post"),
        goodsReceiptPost: has.has("inventory.receipt.post"),
        salesCreate: has.has("sales.invoice.create"),
        salesPost: has.has("sales.invoice.post"),
        receiptPost: has.has("sales.receipt.post"),
        returnPost: has.has("sales.return.post"),
        customersView: has.has("sales.customers.view"),
        customersManage: has.has("sales.customers.manage"),
        salesCancel: has.has("sales.invoice.cancel"),
        suppliersManage: has.has("purchases.suppliers.manage"),
        purchaseInvoice: has.has("purchases.invoice.post"),
        purchaseOrder: has.has("purchases.order.create"),
        purchasePayment: has.has("purchases.payment.post"),
        purchaseReturn: has.has("purchases.return.post"),
        purchaseRate: has.has("purchases.rate.override"),
        hrView: has.has("hr.view"),
        hrEmployees: has.has("hr.employees.manage"),
        hrAttendance: has.has("hr.attendance.manage"),
        hrAdvances: has.has("hr.advances.manage"),
        hrPayrollView: has.has("hr.payroll.view"),
        hrPayrollPrepare: has.has("hr.payroll.prepare"),
        hrPayrollPost: has.has("hr.payroll.post"),
      },
      ...(perms.error ? { permissionsUnavailable: true as const } : {}),
      ...(firstVisit ? { firstVisit: true as const } : {}),
    };
  },

  async listBranches(companyId: string): Promise<BranchRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("branches")
      .select("id,code,name_ar,name_en,address,city,phone,is_active,settings").eq("company_id", companyId).order("code");
    if (error) readFailed("branches", error);
    return (data ?? []).map((b) => {
      const pct = (b.settings as { max_discount_pct?: unknown } | null)?.max_discount_pct;
      return { id: b.id, code: b.code, nameAr: b.name_ar, nameEn: b.name_en, address: b.address, city: b.city, phone: b.phone, isActive: b.is_active,
        maxDiscountPct: typeof pct === "number" || (typeof pct === "string" && /^\d{1,3}(\.\d{1,4})?$/.test(pct)) ? String(pct) : null };
    });
  },

  /**
   * The normal warehouses of the branches the caller can see (RLS: can_access_branch), stopped ones included, for the warehouses screen.
   * The transit warehouse (kind 'transit', no branch) is not a warehouse a member manages or picks, so it is not read.
   */
  async listWarehouses(companyId: string, branchId?: string | null): Promise<WarehouseRow[]> {
    const db = await createServerClient();
    let q = db.from("warehouses")
      .select("id,branch_id,code,name_ar,name_en,address,is_default_sales,is_active")
      .eq("company_id", companyId).eq("kind", "normal");
    if (branchId) q = q.eq("branch_id", branchId);
    const { data, error } = await q.order("code");
    if (error) readFailed("warehouses", error);
    return (data ?? []).filter((w) => w.branch_id).map((w) => ({
      id: w.id, branchId: w.branch_id as string, code: w.code, nameAr: w.name_ar, nameEn: w.name_en, address: w.address,
      isDefaultSales: w.is_default_sales, isActive: w.is_active,
    }));
  },

  async listMembers(companyId: string): Promise<MemberRow[]> {
    const db = await createServerClient();
    const [members, links] = await Promise.all([
      db.from("company_members").select("id,user_id,invited_email,role,status,all_branches")
        .eq("company_id", companyId).order("created_at"),
      db.from("member_branches").select("member_id,branch_id").eq("company_id", companyId),
    ]);
    if (members.error) readFailed("members", members.error);
    if (links.error) readFailed("member_branches", links.error);
    return (members.data ?? []).map((m) => ({
      id: m.id,
      userId: m.user_id,
      email: m.invited_email,
      role: m.role,
      status: m.status as MemberStatus,
      allBranches: m.all_branches,
      branchIds: (links.data ?? []).filter((l) => l.member_id === m.id).map((l) => l.branch_id),
    }));
  },

  /** The branches of one member or invite (none = every branch). */
  async memberBranches(companyId: string, memberId: string): Promise<string[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("member_branches").select("branch_id").eq("company_id", companyId).eq("member_id", memberId);
    if (error) readFailed("member_branches", error);
    return (data ?? []).map((l) => l.branch_id);
  },

  async listTerminals(companyId: string): Promise<TerminalRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("pos_terminals")
      .select("id,code,name,status,branch_id,last_seen_at").eq("company_id", companyId).order("code");
    if (error) readFailed("terminals", error);
    return (data ?? []).map((t) => ({
      id: t.id, code: t.code, name: t.name, status: t.status as TerminalStatus,
      branchId: t.branch_id, lastSeenAt: t.last_seen_at,
    }));
  },

  /**
   * The terminal registered with this device fingerprint (nav N2 round 1, I-1: a registration whose answer was lost), or null. One row
   * at most (unique per company); read under RLS like the list, so only a terminal of the member's branches is found. The fingerprint
   * is never returned.
   */
  async terminalByFingerprint(companyId: string, fingerprint: string): Promise<TerminalRow | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("pos_terminals")
      .select("id,code,name,status,branch_id,last_seen_at").eq("company_id", companyId).eq("device_fingerprint", fingerprint).maybeSingle();
    if (error) readFailed("terminal", error);
    return data ? { id: data.id, code: data.code, name: data.name, status: data.status as TerminalStatus, branchId: data.branch_id, lastSeenAt: data.last_seen_at } : null;
  },

  async listPlans(): Promise<PlanRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("plans").select("code,name,max_branches,max_terminals,max_users").eq("is_active", true).order("code");
    if (error) readFailed("plans", error);
    return (data ?? []).map((p) => ({ code: p.code, name: p.name, maxBranches: p.max_branches, maxTerminals: p.max_terminals, maxUsers: p.max_users }));
  },

  /** Platform admins only; the RPC answers INSUFFICIENT_PERMISSION for everyone else. */
  async adminCompanies(filters: Json = {}): Promise<ActionResult<AdminCompanyRow[]>> {
    const res = await platformRepo.adminCompanyList(filters);
    if (!res.ok) return res;
    const items = (res.data as { items?: Record<string, unknown>[] } | null)?.items ?? [];
    return ok(
      items.map((c) => ({
        id: String(c.id),
        name: String(c.name),
        status: c.status as CompanyStatus,
        planCode: (c.plan_code as string | null) ?? null,
        trialEndsAt: (c.trial_ends_at as string | null) ?? null,
        subscriptionEndsAt: (c.subscription_ends_at as string | null) ?? null,
        maxBranches: Number(c.max_branches),
        maxTerminals: c.max_terminals == null ? null : Number(c.max_terminals),
        maxUsers: c.max_users == null ? null : Number(c.max_users),
      })),
    );
  },

  /**
   * The document of a public share link (/share/[token]): RPC public_document_view through the SESSION-LESS client (anon is the only
   * role that may execute it), so a visitor's own session never widens what the link shows. NOT_FOUND (unknown, revoked, expired) and
   * RATE_LIMITED come back as codes; the token is never logged.
   */
  async publicDocumentView(token: string): Promise<ActionResult<SharedDocument>> {
    const db = await createAnonClient();
    const { data, error, status } = await db.rpc("public_document_view", { p_token: token });
    if (error) {
      const mapped = toActionError({ ...error, status });
      if (mapped.code === "UNKNOWN") console.error("rpc failed", rpcFailureLog(error, status, token));
      return fail(mapped.code, mapped.detail);
    }
    return ok(data as unknown as SharedDocument);
  },

  /**
   * The same document for a signed-in member (document_view: whoever may make its link; no link is made), to print inside the app. null = no
   * paper for him: absent, not his (alike), or a draft that has none. Any other failure throws: a paper never comes out of a failed read.
   */
  async documentView(companyId: string, type: InAppPaper, id: string): Promise<SharedDocument | null> {
    const db = await createServerClient();
    const { data, error, status } = await db.rpc("document_view", { p_company_id: companyId, p_doc_type: type, p_doc_id: id });
    if (!error) return data as unknown as SharedDocument;
    const { code } = toActionError({ ...error, status });
    if (code === "NOT_FOUND" || code === "NOT_A_MEMBER" || code === "VALIDATION_FAILED") return null;
    return readFailed("printed document", error);
  },
};

/**
 * What an unknown RPC failure says about itself, for the log: code and status, the error's "<name>: <message>" (supabase-js writes a
 * fetch that threw that way, with code '' and status 0), and the "Caused by:" line of its details when there is one (e.g. ECONNREFUSED).
 * Never the stack, and the secret (a share token) is masked wherever it appears.
 */
function rpcFailureLog(error: { code?: string; message?: string; details?: string | null }, status: number, secret: string) {
  const mask = (s: string) => (secret ? s.split(secret).join("[token]") : s).slice(0, 500);
  const cause = /^Caused by: (.+)$/m.exec(error.details ?? "")?.[1];
  return { code: error.code, status, message: mask(error.message ?? ""), ...(cause ? { cause: mask(cause) } : {}) };
}

export type PlatformRepo = typeof platformRepo;
