"use server";

import type { z } from "zod";
import { fail, validationFailed } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import { platformService } from "./service";
import {
  acceptInviteSchema,
  approveTerminalSchema,
  createCompanySchema,
  inviteMemberSchema,
  setPinSchema,
  suspendMemberSchema,
  updateMemberSchema,
  upsertBranchSchema,
} from "./schemas";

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

export async function createCompanyAction(input: unknown) {
  return run(createCompanySchema, input, platformService.createCompany);
}

export async function inviteMemberAction(input: unknown) {
  return run(inviteMemberSchema, input, platformService.inviteMember);
}

export async function acceptInviteAction(input: unknown) {
  return run(acceptInviteSchema, input, platformService.acceptInvite);
}

export async function upsertBranchAction(input: unknown) {
  return run(upsertBranchSchema, input, platformService.upsertBranch);
}

export async function updateMemberAction(input: unknown) {
  return run(updateMemberSchema, input, platformService.updateMember);
}

export async function suspendMemberAction(input: unknown) {
  return run(suspendMemberSchema, input, platformService.suspendMember);
}

export async function setPinAction(input: unknown) {
  return run(setPinSchema, input, platformService.setPin);
}

export async function approveTerminalAction(input: unknown) {
  return run(approveTerminalSchema, input, platformService.approveTerminal);
}
