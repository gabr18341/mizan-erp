"use client";

import { useEffect } from "react";
import { firstSeenAction } from "../actions";

/**
 * Drawn once in a member's life (T010): the shell's permissions read says that he accepted an invitation and has not opened the company yet. From an
 * effect, so that a page only fetched ahead of a click does not count as a visit. A call that is lost is made again by his next page.
 */
export function FirstVisit({ companyId }: { companyId: string }) {
  useEffect(() => {
    void firstSeenAction({ companyId }).catch(() => undefined);
  }, [companyId]);
  return null;
}
