"use client";

import { useRouter } from "next/navigation";
import { Button } from "@/components/ui/Button";

/** Design previews only: re-reads the page like `router.refresh()` after a change elsewhere (client state is kept). */
export function PreviewRefresh() {
  const router = useRouter();
  return <Button onClick={() => router.refresh()}>حدّث الصفحة (معاينة)</Button>;
}
