import { z } from "zod";
import { earlierSchema } from "@/lib/actions/earlier-schema";
import { isLogoPath, logoProblem } from "./logo";

// Light UX-level validation, shared by forms and Actions. The RPCs remain the authority (TRD 08 §2).
const text = (max: number) => z.string().trim().min(1).max(max);
/** A password to be: 8 characters at least, 72 BYTES at most (what Supabase keeps; an Arabic letter is two). Said before anything is sent. */
const newPassword = z.string().min(8).superRefine((s, ctx) => {
  if (new TextEncoder().encode(s).length > 72) ctx.addIssue({ code: "too_big", maximum: 72, origin: "string", inclusive: true, input: s });
});
const optionalText = (max: number) => z.string().trim().max(max).optional();

export const createCompanySchema = z.object({
  requestId: z.uuid(),
  name: text(120),
  branchName: text(120),
  activityType: z.enum(["supermarket", "wholesale", "other"]).optional(),
  usdRate: z.number().positive().lt(1_000_000_000_000).optional(),
  taxEnabled: z.boolean().optional(),
});
export type CreateCompanyInput = z.infer<typeof createCompanySchema>;

export const inviteMemberSchema = z.object({
  earlier: earlierSchema,
  companyId: z.uuid(),
  email: z.email().max(254),
  role: text(40),
  branchIds: z.array(z.uuid()).default([]),
});
export type InviteMemberInput = z.infer<typeof inviteMemberSchema>;

export const acceptInviteSchema = z.object({ token: text(200) });
export type AcceptInviteInput = z.infer<typeof acceptInviteSchema>;
/** T010: joining from the invitations of one's own e-mail, without the link. */
export const acceptInvitationSchema = z.object({ memberId: z.uuid() });
export type AcceptInvitationInput = z.infer<typeof acceptInvitationSchema>;

/** T010: any text is a question («is this link right?»), so a cut or wrong one is asked too and gets the same answer as an unknown one. */
export const previewInviteSchema = z.object({ token: z.string().max(200), codeAsked: z.boolean().optional() });
export type PreviewInviteInput = z.infer<typeof previewInviteSchema>;

/** T010: his name and the password he will sign in with (the e-mail is the invited one, never typed). */
export const inviteSignupSchema = z.object({ name: text(120), password: newPassword });

export const upsertBranchSchema = z.object({
  requestId: z.uuid().optional(),
  companyId: z.uuid(),
  id: z.uuid().optional(),
  code: optionalText(40),
  nameAr: text(120),
  // null clears the value on edit (the RPC accepts JSON null); an absent key leaves it unchanged.
  nameEn: optionalText(120).nullable(),
  address: optionalText(300).nullable(),
  city: optionalText(100).nullable(),
  phone: optionalText(40).nullable(),
  isActive: z.boolean().optional(),
  // nav round N4 item 4: the branch discount limit, 0..100 with at most 2 decimals; null removes it (limit 0), absent = unchanged
  maxDiscountPct: z.string().trim().regex(/^\d{1,3}(\.\d{1,2})?$/).refine((v) => Number(v) <= 100, { message: "invalid" }).nullable().optional(),
});
export type UpsertBranchInput = z.infer<typeof upsertBranchSchema>;

// warehouse_upsert: a new warehouse needs a branch, a code and an Arabic name; an edit sends only what changes (the RPC keeps the rest).
// null clears the English name. The branch of an existing warehouse cannot change (the RPC says so).
export const upsertWarehouseSchema = z
  .object({
  requestId: z.uuid().optional(),
    companyId: z.uuid(),
    id: z.uuid().optional(),
    branchId: z.uuid().optional(),
    code: z.string().trim().regex(/^[A-Za-z0-9_-]{1,20}$/).optional(),
    nameAr: text(120).optional(),
    nameEn: optionalText(120).nullable(),
    address: optionalText(300).nullable(),
    isDefaultSales: z.boolean().optional(),
    isActive: z.boolean().optional(),
  })
  .superRefine((v, ctx) => {
    if (v.id) return;
    for (const key of ["branchId", "code", "nameAr"] as const) {
      if (v[key] === undefined) ctx.addIssue({ code: "custom", path: [key], message: "required" });
    }
  });
export type UpsertWarehouseInput = z.infer<typeof upsertWarehouseSchema>;

export const updateMemberSchema = z
  .object({
    companyId: z.uuid(),
    memberId: z.uuid(),
    role: text(40).optional(),
    allBranches: z.boolean().optional(),
    branchIds: z.array(z.uuid()).optional(),
  })
  .refine(
    (v) => v.role !== undefined || v.allBranches !== undefined || v.branchIds !== undefined,
    { message: "empty patch", path: ["patch"] },
  );
export type UpdateMemberInput = z.infer<typeof updateMemberSchema>;

export const suspendMemberSchema = z.object({
  companyId: z.uuid(),
  memberId: z.uuid(),
});
export type SuspendMemberInput = z.infer<typeof suspendMemberSchema>;

export const clearPosPinSchema = z.object({
  companyId: z.uuid(),
  memberId: z.uuid(),
});
export type ClearPosPinInput = z.infer<typeof clearPosPinSchema>;

export const setPinSchema = z.object({
  companyId: z.uuid(),
  pin: z.string().regex(/^[0-9]{4,6}$/),
});
export type SetPinInput = z.infer<typeof setPinSchema>;

export const approveTerminalSchema = z.object({
  companyId: z.uuid(),
  terminalId: z.uuid(),
});
export type ApproveTerminalInput = z.infer<typeof approveTerminalSchema>;

// terminal_register: the device (a random fingerprint made per attempt in the browser, kept only until the answer is known), its branch and an optional
// name (the RPC names it by its code when empty). The RPC checks pos.use at that branch.
export const registerTerminalSchema = z.object({
  companyId: z.uuid(),
  branchId: z.uuid(),
  fingerprint: text(200),
  name: z.string().trim().max(80).default(""),
});
export type RegisterTerminalInput = z.infer<typeof registerTerminalSchema>;

export const findTerminalSchema = z.object({ companyId: z.uuid(), fingerprint: text(200) });
export type FindTerminalInput = z.infer<typeof findTerminalSchema>;

export const loginSchema = z.object({
  email: z.email().max(254),
  password: z.string().min(1).max(200),
});
export type LoginInput = z.infer<typeof loginSchema>;

export const signupSchema = z.object({
  email: z.email().max(254),
  password: newPassword,
});
export type SignupInput = z.infer<typeof signupSchema>;

export const emailOnlySchema = z.object({ email: z.email().max(254) });
export type EmailOnlyInput = z.infer<typeof emailOnlySchema>;

// New password (min 8, same bounds as sign-up) typed twice; a mismatch is reported on the `confirm` field.
export const resetPasswordSchema = z
  .object({ password: newPassword, confirm: z.string() })
  .refine((v) => v.password === v.confirm, { path: ["confirm"], message: "mismatch" });
export type ResetPasswordInput = z.infer<typeof resetPasswordSchema>;

const months = z.number().int().min(1).max(36);
const paymentNote = z.string().trim().max(500).optional();

export const adminActivateSchema = z.object({
  companyId: z.uuid(),
  planCode: text(40),
  months,
  paymentNote,
});
export type AdminActivateInput = z.infer<typeof adminActivateSchema>;

/** `endsAt`: the end the page shows. The months are added to the end there is, so a repeat after a lost answer would add them twice. */
export const adminExtendSchema = z.object({ companyId: z.uuid(), requestId: z.uuid().optional(), months, paymentNote, endsAt: z.string().max(40).nullable() });
export type AdminExtendInput = z.infer<typeof adminExtendSchema>;

export const adminSuspendSchema = z.object({ companyId: z.uuid(), reason: text(500) });
export type AdminSuspendInput = z.infer<typeof adminSuspendSchema>;

/** T005 task 2: support clears a member's approval and POS PINs (the sole owner who forgot them); the reason is kept in the company's audit log. */
export const adminClearPinsSchema = z.object({ companyId: z.uuid(), memberId: z.uuid(), reason: text(400) });
export type AdminClearPinsInput = z.infer<typeof adminClearPinsSchema>;

/** fix round 1 (I4): support finds the member by ONE exact e-mail or phone (the RPC refuses a partial query). */
export const adminFindMemberSchema = z.object({ companyId: z.uuid(), query: text(254) });
export type AdminFindMemberInput = z.infer<typeof adminFindMemberSchema>;

export const revokeTerminalSchema = approveTerminalSchema;
export type RevokeTerminalInput = ApproveTerminalInput;

/**
 * company_update_settings for the company settings page (nav round N4 item 5): one section's key at a time, each REPLACING the stored value
 * whole (null removes it: back to the defaults). The server validates every rule (lengths, placeholders, scale bounds); these are shapes.
 */
export const companySettingsSchema = z.object({
  companyId: z.uuid(),
  settings: z.object({
    whatsapp_template: z.partialRecord(z.enum(["invoice", "sales_return", "customer_receipt", "statement", "reminder"]), z.string().max(1200)).nullable().optional(),
    scale_barcode: z.object({
      prefixes: z.array(z.string().max(4)).max(20).optional(),
      item_code_length: z.number().int().optional(),
      value_kind: z.enum(["weight", "price"]).optional(),
      decimals: z.number().int().optional(),
    }).strict().nullable().optional(),
    // T009: printed under invoices and quotes (the server cleans and judges each value)
    invoice_footer: z.string().max(2000).nullable().optional(),
    print_bank_accounts: z.array(z.object({ bank_name: z.string().max(200), account_name: z.string().max(400), account_no: z.string().max(80), iban: z.string().max(80).optional() }).strict()).max(2).nullable().optional(),
    receipt: z.object({ width: z.union([z.literal(58), z.literal(80)]).optional(), footer: z.string().max(400).optional() }).strict().nullable().optional(),
  }).strict().refine((v) => Object.keys(v).length === 1, { message: "invalid" }),
});
export type CompanySettingsInput = z.infer<typeof companySettingsSchema>;

// ------------------------------------------------------------------ M3: the company's legal identity (company_profile_update, migration 20270121000003)
const profileText = (max: number) => z.string().max(max).nullable().optional();
/** «بيانات الشركة»: the fields that changed (a text, or null to clear); the server checks each against its rule and length. */
export const companyProfileSchema = z.object({
  companyId: z.uuid(),
  profile: z.object({
    legal_name: profileText(400), name_en: profileText(400), tax_number: profileText(100), commercial_registration: profileText(100),
    address: profileText(1000), city: profileText(200), country: profileText(200), phone: profileText(60), email: profileText(400),
  }).strict().refine((v) => Object.keys(v).length >= 1, { message: "invalid" }),
});
export type CompanyProfileInput = z.infer<typeof companyProfileSchema>;

// ------------------------------------------------------------------ T004 follow-ups Task 6: the company logo (migration 20270113000020)
/** «ارفع الشعار»: the file is checked here (type, 200 KB) and again by the bucket; the storage policy checks settings.manage. */
export const companyLogoUploadSchema = z.object({
  companyId: z.uuid(),
  file: z.instanceof(File).refine((f) => logoProblem(f) !== "type", { message: "type" })
    .refine((f) => logoProblem(f) !== "size", { message: "size" }),
});
export type CompanyLogoUploadInput = z.infer<typeof companyLogoUploadSchema>;
export const companyRefSchema = z.object({ companyId: z.uuid() });
export type CompanyRefInput = z.infer<typeof companyRefSchema>;
/** The till downloads the logo the bootstrap names (only an object of the company's own logo folder). */
export const companyLogoReadSchema = z.object({ companyId: z.uuid(), path: z.string().max(200) })
  .refine((v) => isLogoPath(v.companyId, v.path), { message: "invalid", path: ["path"] });

/** pos_quick_buttons_set (nav round N4 item 6): a branch's whole ordered list; the server checks items, units, labels and the maximum. */
export const quickButtonsSchema = z.object({
  companyId: z.uuid(),
  branchId: z.uuid(),
  buttons: z.array(z.object({ itemId: z.uuid(), itemUnitId: z.uuid().optional(), label: z.string().trim().min(1).max(60).optional() })).max(40),
});
export type QuickButtonsInput = z.infer<typeof quickButtonsSchema>;

// ------------------------------------------------------------------ nav round N4 item 7 (migrations 20270113000007-10, 13)
/** member_change_pin: the current approval PIN and a new one (null = clear the PIN). */
export const changePinSchema = z.object({
  companyId: z.uuid(),
  currentPin: z.string().regex(/^[0-9]{4,6}$/),
  newPin: z.string().regex(/^[0-9]{4,6}$/).nullable(),
});
export type ChangePinInput = z.infer<typeof changePinSchema>;
/** member_clear_pin / member_invite_reissue / member_invite_cancel / member_reactivate: one member. */
export const memberRefSchema = z.object({ companyId: z.uuid(), memberId: z.uuid() });
export type MemberRefInput = z.infer<typeof memberRefSchema>;
