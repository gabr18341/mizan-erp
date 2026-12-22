"use client";

import { useRef, useState } from "react";
import { recordedIn } from "@/lib/actions/recorded-read";
import type { Earlier } from "@/lib/actions/recorded-read";
import type { ActionResult } from "@/lib/actions/result";

type Answer = ActionResult<unknown> | undefined;
/** What is not known since the last answer: from when, under which names, with which contents. */
type Sent = { at: number; names: string[]; contents: string[] } | undefined;

/**
 * For the two creates whose RPC takes no request id, because it refuses a second one itself: a member's invite (one per address) and a payroll run
 * (one per month and branch). After a lost answer a changed press would record a second one, and an unchanged one be refused without a word of
 * the first: `send(name, input)` is the input with what the presses of unknown end were sent with, so the server names what they made.
 */
export function useLostName() {
  const sent = useRef<Sent>(undefined);
  /** what was not known before the press now on its way */
  const before = useRef<Sent>(undefined);
  /** what this page recorded itself since it was opened */
  const mine = useRef<string[]>([]);
  const [earlier, setEarlier] = useState<ActionResult<unknown> | null>(null);
  return {
    earlier,
    send<P extends object>(name: string, input: P): P & { earlier?: Earlier } {
      setEarlier(null);
      const was = (before.current = sent.current);
      const content = JSON.stringify(input);
      const add = (list: string[] | undefined, x: string) => [...new Set([...(list ?? []), x])].slice(-20);
      sent.current = { at: was?.at ?? Date.now(), names: add(was?.names, name.trim()), contents: add(was?.contents, content) };
      return was ? { ...input, earlier: { names: was.names, agoMs: Math.max(0, Date.now() - was.at), same: was.contents.length === 1 && was.contents[0] === content, known: mine.current } } : input;
    },
    refused(res: Answer): boolean {
      // no answer, or the server had none from the database: this press may have made it too
      if (!res || (!res.ok && res.code === "UNKNOWN")) return false;
      const named = recordedIn(res) !== null;
      if (named) setEarlier(res);
      if (res.ok) {
        const d = (res.data ?? {}) as { id?: unknown; member_id?: unknown };
        mine.current.push(...[d.member_id ?? d.id].filter((x) => typeof x === "string"));
      }
      // refused for another reason: this press made nothing, what is not known of the presses before it stays
      sent.current = res.ok || named ? undefined : before.current;
      return named;
    },
  };
}
