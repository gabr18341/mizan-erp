import { Suspense } from "react";
import { ShellSkeleton } from "@/components/ShellSkeleton";
import { CompanyShell } from "./CompanyShell";

export default function CompanyLayout({ children, params }: LayoutProps<"/[companyId]">) {
  return (
    <Suspense fallback={<ShellSkeleton />}>
      <CompanyShell params={params}>{children}</CompanyShell>
    </Suspense>
  );
}
