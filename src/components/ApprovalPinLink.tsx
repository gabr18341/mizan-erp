"use client";

import { usePathname, useSearchParams } from "next/navigation";
import { Link } from "@/components/ui/Link";
import { withReturn } from "@/lib/nav/return-path";

/**
 * «اضبط رمز الموافقات» (nav round N2): the way from an approval dialog's "wrong PIN, or this approver has not set one" to the
 * approval-PIN page, and back to this page (`return`) once it is set. Shown only after a refused PIN, so it never renders on the server.
 */
export function ApprovalPinLink({ companyId, label }: { companyId: string; label: string }) {
  const pathname = usePathname();
  const search = useSearchParams().toString();
  return <Link tap href={withReturn(`/${companyId}/settings/approval-pin`, search ? `${pathname}?${search}` : pathname)}>{label}</Link>;
}
