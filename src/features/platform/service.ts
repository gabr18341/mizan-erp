import "server-only";
import type { Json } from "@/types/database";
import type { ActionResult } from "@/lib/actions/result";
import { platformRepo } from "./repository";
import type { PlatformRepo } from "./repository";
import type {
  AcceptInviteInput,
  ApproveTerminalInput,
  CreateCompanyInput,
  InviteMemberInput,
  SetPinInput,
  SuspendMemberInput,
  UpdateMemberInput,
  UpsertBranchInput,
} from "./schemas";

type Res = Promise<ActionResult<Json>>;

/**
 * Platform service: input shaping (camelCase form fields -> RPC payloads) and coordination only.
 * No permission or business rules here; the RPCs authorize and validate. Inputs are already
 * zod-validated by the Action. The repository is injected for tests.
 */
export function makePlatformService(repo: PlatformRepo) {
  return {
    currentUserId: () => repo.currentUserId(),

    createCompany: (i: CreateCompanyInput): Res =>
      repo.onboardingCreateCompany({
        request_id: i.requestId,
        name: i.name,
        branch_name: i.branchName,
        activity_type: i.activityType,
        usd_rate: i.usdRate,
        tax_enabled: i.taxEnabled,
      }),

    inviteMember: (i: InviteMemberInput): Res =>
      repo.memberInvite(i.companyId, i.email, i.role, i.branchIds),

    acceptInvite: (i: AcceptInviteInput): Res => repo.memberAcceptInvite(i.token),

    upsertBranch: (i: UpsertBranchInput): Res =>
      repo.branchUpsert(i.companyId, {
        id: i.id,
        code: i.code,
        name_ar: i.nameAr,
        name_en: i.nameEn,
        address: i.address,
        phone: i.phone,
        is_active: i.isActive,
      }),

    updateMember: (i: UpdateMemberInput): Res =>
      repo.memberUpdate(i.companyId, i.memberId, {
        role: i.role,
        all_branches: i.allBranches,
        branch_ids: i.branchIds,
      }),

    suspendMember: (i: SuspendMemberInput): Res => repo.memberSuspend(i.companyId, i.memberId),

    setPin: (i: SetPinInput): Res => repo.memberSetPin(i.companyId, i.pin),

    approveTerminal: (i: ApproveTerminalInput): Res =>
      repo.terminalApprove(i.companyId, i.terminalId),
  };
}

export type PlatformService = ReturnType<typeof makePlatformService>;

export const platformService = makePlatformService(platformRepo);
