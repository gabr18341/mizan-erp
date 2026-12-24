"use client";

import { useEffect, useRef, useState } from "react";
import type { ThumbStore } from "@/pos/item-thumbs";
import { createThumbView } from "@/pos/thumb-view";

const NONE: Readonly<Record<string, string>> = {};

/** T009: the pictures the device has for the cards on screen, by path. Read after the cards are drawn: they show their placeholder until then (thumb-view.ts). */
export function useThumbs(store: ThumbStore | null, paths: string[]): Readonly<Record<string, string>> {
  const [urls, setUrls] = useState(NONE);
  const view = useRef<ReturnType<typeof createThumbView> | null>(null);
  useEffect(() => {
    if (!store) return;
    const v = createThumbView(store, setUrls);
    view.current = v;
    return () => { v.stop(); view.current = null; };
  }, [store]);
  const key = paths.join("|");
  useEffect(() => { view.current?.show(key === "" ? [] : key.split("|")); }, [store, key]);
  return urls;
}
