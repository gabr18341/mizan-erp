"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";

/**
 * «ابدأ مستنداً جديداً»: the key of a form and what makes it a new one, with nothing of the last document: fields, ids, what is locked. An
 * address that names a draft or an order (`named`) is left for the plain one instead: the page keys the form on them.
 */
export function useStartOver(named: boolean): [number, () => void] {
  const [again, setAgain] = useState(0);
  const router = useRouter();
  return [again, () => {
    if (!named) return setAgain((n) => n + 1);
    const q = new URLSearchParams(window.location.search);
    q.delete("draft");
    q.delete("order");
    router.replace([window.location.pathname, q.toString()].filter(Boolean).join("?"));
  }];
}
