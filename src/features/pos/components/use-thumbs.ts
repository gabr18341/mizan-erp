"use client";

import { useEffect, useState } from "react";
import type { ThumbStore } from "@/pos/item-thumbs";

/**
 * T009: the pictures the device has for the cards on screen, by path. Read after the cards are drawn (they show their placeholder until then) and again when
 * a round brought new ones; the ones already read are kept, so a search never makes a picture blink.
 */
export function useThumbs(store: ThumbStore | null, paths: string[]): Record<string, string> {
  const [urls, setUrls] = useState<Record<string, string>>({});
  const [round, setRound] = useState(0);
  useEffect(() => store?.subscribe(() => setRound((n) => n + 1)), [store]);
  const key = paths.join("|");
  useEffect(() => {
    if (!store || key === "") return;
    let live = true;
    void store.get(key.split("|")).then((got) => {
      if (live) setUrls((x) => (Object.keys(got).every((p) => x[p] === got[p]) ? x : { ...x, ...got }));
    });
    return () => { live = false; };
  }, [store, key, round]);
  return urls;
}
