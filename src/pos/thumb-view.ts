// The pictures of the cards on screen (T009), read from the device's own store (item-thumbs.ts) as seldom as can be: only the paths on screen that are not
// held yet, and after an arrival only when one of those is among what arrived. Reading a picture is a disk read on a phone that is selling. Pure, no React.
import type { ThumbStore } from "./item-thumbs";

/** the most pictures held in memory; past it only those on screen stay */
const HELD_MOST = 400;

export function createThumbView(store: ThumbStore, onChange: (urls: Readonly<Record<string, string>>) => void) {
  let held: Record<string, string> = {};
  let screen: string[] = [];
  let reading = new Set<string>();
  let live = true;

  async function read(paths: string[]): Promise<void> {
    const want = paths.filter((p) => !(p in held) && !reading.has(p));
    if (want.length === 0) return;
    for (const p of want) reading.add(p);
    const mine = reading;
    const got = await store.get(want);
    if (!live || mine !== reading) return; // closed, or let go meanwhile
    for (const p of want) reading.delete(p);
    if (Object.keys(got).length === 0) return;
    const all = { ...held, ...got };
    held = Object.keys(all).length > HELD_MOST ? Object.fromEntries(screen.concat(want).flatMap((p) => (p in all ? [[p, all[p]]] : []))) : all;
    onChange(held);
  }
  const off = store.subscribe((arrived) => {
    if (arrived === null) {
      held = {};
      reading = new Set();
      onChange(held);
    } else void read(screen.filter((p) => arrived.has(p)));
  });
  return {
    /** the paths of the cards on screen now */
    show(paths: string[]): void {
      screen = paths;
      void read(paths);
    },
    stop(): void {
      live = false;
      off();
    },
  };
}
