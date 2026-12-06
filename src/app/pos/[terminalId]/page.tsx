"use client";

import dynamic from "next/dynamic";
import { useParams } from "next/navigation";

// The point of sale of one terminal (TRD 04 §1): a client page only. Everything it shows comes from the device's IndexedDB (no server
// render), so it works after a reload without the network: the service worker keeps this page and its scripts.
const PosApp = dynamic(() => import("@/features/pos/components/PosApp").then((m) => m.PosApp), { ssr: false });

export default function PosPage() {
  const { terminalId } = useParams<{ terminalId: string }>();
  return <PosApp terminalId={terminalId} />;
}
