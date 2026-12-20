"use server";

import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import type { z } from "zod";
import { RECOVERY_COOKIE, RECOVERY_COOKIE_PATH } from "@/lib/actions/auth-recovery";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { AdminMemberMatch, TerminalRow } from "@/types/platform";
import { platformService } from "./service";
import {
  acceptInviteSchema,
  adminActivateSchema,
  adminExtendSchema,
  adminSuspendSchema,
  adminClearPinsSchema,
  adminFindMemberSchema,
  approveTerminalSchema,
  createCompanySchema,
  findTerminalSchema,
  inviteMemberSchema,
  registerTerminalSchema,
  revokeTerminalSchema,
  setPinSchema,
  clearPosPinSchema,
  suspendMemberSchema,
  updateMemberSchema,
  changePinSchema,
  companySettingsSchema,
  companyProfileSchema,
  companyLogoReadSchema,
  companyLogoUploadSchema,
  companyRefSchema,
  memberRefSchema,
  quickButtonsSchema,
  upsertBranchSchema,
  upsertWarehouseSchema,
} from "./schemas";

// Inputs are typed with z.input (so callers such as useActionMutation infer them) but still validated at runtime.
// Not exported: a "use server" module may only export async functions.
// Order per TRD 08 §2: zod first, then session, then exactly one service call.
async function run<S extends z.ZodType>(
  schema: S,
  input: unknown,
  call: (data: z.output<S>) => Promise<ActionResult<Json>>,
): Promise<ActionResult<Json>> {
  const parsed = schema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return call(parsed.data);
}

export async function createCompanyAction(input: z.input<typeof createCompanySchema>) {
  return run(createCompanySchema, input, platformService.createCompany);
}

export async function inviteMemberAction(input: z.input<typeof inviteMemberSchema>) {
  return run(inviteMemberSchema, input, platformService.inviteMember);
}

export async function acceptInviteAction(input: z.input<typeof acceptInviteSchema>) {
  return run(acceptInviteSchema, input, platformService.acceptInvite);
}

export async function upsertBranchAction(input: z.input<typeof upsertBranchSchema>) {
  return run(upsertBranchSchema, input, platformService.upsertBranch);
}

export async function upsertWarehouseAction(input: z.input<typeof upsertWarehouseSchema>) {
  return run(upsertWarehouseSchema, input, platformService.upsertWarehouse);
}

export async function updateMemberAction(input: z.input<typeof updateMemberSchema>) {
  return run(updateMemberSchema, input, platformService.updateMember);
}

export async function suspendMemberAction(input: z.input<typeof suspendMemberSchema>) {
  return run(suspendMemberSchema, input, platformService.suspendMember);
}

export async function setPinAction(input: z.input<typeof setPinSchema>) {
  return run(setPinSchema, input, platformService.setPin);
}

/** members.manage clears a member's forgotten POS PIN (member_clear_pos_pin; audited, never sets or reads a PIN). */
export async function clearPosPinAction(input: z.input<typeof clearPosPinSchema>) {
  return run(clearPosPinSchema, input, platformService.clearPosPin);
}

export async function approveTerminalAction(input: z.input<typeof approveTerminalSchema>) {
  return run(approveTerminalSchema, input, platformService.approveTerminal);
}

// Sign-in, sign-up, resend and password recovery run in the browser (src/lib/auth/browser-auth.ts), not as Actions.
/**
 * Ends the recovery window once the password has changed (the cookie is httpOnly, so only the server can clear it) and
 * leaves for the visitor's home (onboarding or the company). It must redirect: deleting the cookie makes Next re-render the
 * current route, and the gated /reset-password would send the visitor to /forgot-password.
 * It redirects straight to the destination, not to "/": "/" only redirects again, and its prerendered shell is empty, so
 * the router would swap the "password changed" message for a blank page while "/" resolves (Cache Components keeps the
 * old route only as a hidden copy). Going straight there keeps the message on screen until the destination renders.
 */
export async function clearRecoveryAction(): Promise<never> {
  (await cookies()).delete({ name: RECOVERY_COOKIE, path: RECOVERY_COOKIE_PATH });
  redirect(await platformService.homePath());
}

export async function logoutAction() {
  return platformService.signOut();
}

export async function adminActivateAction(input: z.input<typeof adminActivateSchema>) {
  return run(adminActivateSchema, input, platformService.adminActivate);
}

export async function adminExtendAction(input: z.input<typeof adminExtendSchema>) {
  return run(adminExtendSchema, input, platformService.adminExtend);
}

export async function adminSuspendAction(input: z.input<typeof adminSuspendSchema>) {
  return run(adminSuspendSchema, input, platformService.adminSuspend);
}

export async function adminClearPinsAction(input: z.input<typeof adminClearPinsSchema>) {
  return run(adminClearPinsSchema, input, platformService.adminClearPins);
}

export async function adminFindMemberAction(input: z.input<typeof adminFindMemberSchema>): Promise<ActionResult<AdminMemberMatch[]>> {
  return (await run(adminFindMemberSchema, input, platformService.adminFindMember)) as ActionResult<AdminMemberMatch[]>;
}

export async function revokeTerminalAction(input: z.input<typeof revokeTerminalSchema>) {
  return run(revokeTerminalSchema, input, platformService.revokeTerminal);
}

/** This device asks to become a POS terminal (terminal_register: pos.use at the branch; it starts pending until approved). */
export async function registerTerminalAction(input: z.input<typeof registerTerminalSchema>) {
  return run(registerTerminalSchema, input, platformService.registerTerminal);
}

/** The terminal a lost registration answer created (looked up by the attempt's fingerprint under RLS), or null. */
export async function findTerminalAction(input: z.input<typeof findTerminalSchema>): Promise<ActionResult<TerminalRow | null>> {
  const parsed = findTerminalSchema.safeParse(input);
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return platformService.findTerminal(parsed.data);
}

/** A section of the company settings page (company_update_settings; the owner: settings.manage is checked by the RPC). */
export async function updateCompanySettingsAction(input: z.input<typeof companySettingsSchema>) {
  return run(companySettingsSchema, input, platformService.updateCompanySettings);
}

/** M3 «بيانات الشركة»: the company's legal identity (company_profile_update; settings.manage is checked by the RPC). */
export async function updateCompanyProfileAction(input: z.input<typeof companyProfileSchema>) {
  return run(companyProfileSchema, input, platformService.updateCompanyProfile);
}

/**
 * Task 6 «ارفع الشعار» (FormData: file): PNG / JPEG / WebP up to 200 KB, stored as a new object (upsert:false), then company_update_settings
 * {logo_path}. settings.manage is checked by the storage policy and by the RPC.
 */
export async function uploadCompanyLogoAction(companyId: string, form: FormData): Promise<ActionResult<{ path: string }>> {
  const parsed = companyLogoUploadSchema.safeParse({ companyId, file: form.get("file") });
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return platformService.uploadCompanyLogo(parsed.data);
}

/** Task 6 «احذف الشعار»: company_update_settings {logo_path: null}. */
export async function removeCompanyLogoAction(companyId: string): Promise<ActionResult<null>> {
  const parsed = companyRefSchema.safeParse({ companyId });
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return platformService.removeCompanyLogo(parsed.data.companyId);
}

/** Task 6: the till downloads the logo the bootstrap / delta named, to print it offline (company_logos_select: an active member). */
export async function companyLogoAction(companyId: string, path: string): Promise<ActionResult<{ type: string; base64: string }>> {
  const parsed = companyLogoReadSchema.safeParse({ companyId, path });
  if (!parsed.success) return validationFailed(parsed.error);
  if (!(await platformService.currentUserId())) return fail("NOT_AUTHENTICATED");
  return platformService.companyLogo(parsed.data.path);
}

/** «احفظ الأزرار» of a branch's POS quick buttons (pos_quick_buttons_set; terminals.manage at the branch is checked by the RPC). */
export async function setQuickButtonsAction(input: z.input<typeof quickButtonsSchema>) {
  return run(quickButtonsSchema, input, platformService.setQuickButtons);
}

// ------------------------------------------------------------------ nav round N4 item 7 (the N5 contracts)
/** Change one's own approval PIN with the current one (member_change_pin); newPin null clears it. A wrong current PIN is an ok answer {ok:false}. */
export async function changePinAction(input: z.input<typeof changePinSchema>) {
  return run(changePinSchema, input, platformService.changePin);
}
/** «امسح رمز الموافقات» of another member (member_clear_pin, members.manage). */
export async function clearPinAction(input: z.input<typeof memberRefSchema>) {
  return run(memberRefSchema, input, platformService.clearPin);
}
/** «أعد إصدار الدعوة»: a new 7-day link; the old one stops working (member_invite_reissue). */
export async function reissueInviteAction(input: z.input<typeof memberRefSchema>) {
  return run(memberRefSchema, input, platformService.reissueInvite);
}
/** «ألغِ الدعوة» (member_invite_cancel). */
export async function cancelInviteAction(input: z.input<typeof memberRefSchema>) {
  return run(memberRefSchema, input, platformService.cancelInvite);
}
/** «أعد تفعيل العضو» (member_reactivate). */
export async function reactivateMemberAction(input: z.input<typeof memberRefSchema>) {
  return run(memberRefSchema, input, platformService.reactivateMember);
}
/** «أعد تفعيل الجهاز»: a revoked terminal back to active (terminal_reinstate, terminals.manage). */
export async function reinstateTerminalAction(input: z.input<typeof revokeTerminalSchema>) {
  return run(revokeTerminalSchema, input, platformService.reinstateTerminal);
}
