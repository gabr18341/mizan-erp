// What the till's connection bar says about the queue (N4b round 2, minor 1): a parked drawer movement belongs to another cashier and waits
// for him on this device, so it is not "waiting to upload" for the member at the till; the parked banner explains it. The bar counts
// `pending − parked` and takes its tone from that count.
type QueueStatus = { online: boolean; pending: number; parked: readonly unknown[]; rejected: number; stopped?: unknown };

export type ConnectionTone = "online" | "offline" | "syncing" | "problem";

export function connectionState(status: QueueStatus): { waiting: number; tone: ConnectionTone } {
  const waiting = Math.max(0, status.pending - status.parked.length);
  const tone = status.rejected > 0 || status.stopped ? "problem" : !status.online ? "offline" : waiting > 0 ? "syncing" : "online";
  return { waiting, tone };
}
