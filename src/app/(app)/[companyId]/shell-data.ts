import { cache } from "react";
import { z } from "zod";
import { platformService } from "@/features/platform/service";

/**
 * Shell data for one company, deduplicated per request (layout and page share one read).
 * The id comes from the URL and is untrusted: a malformed id and a company the user cannot see
 * both give null, and RLS is what decides visibility.
 */
export const getShell = cache(async (companyId: string) =>
  z.uuid().safeParse(companyId).success ? platformService.shellData(companyId) : null,
);
