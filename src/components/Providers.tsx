"use client";

import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useState } from "react";
import type { ReactNode } from "react";
// Loaded here on purpose: what the root layout loads is not packed again into the shell's and each page's files (3.6 KB a page:
// the button, its icon and spinner, and next/link under them).
import "@/components/ui/Button";
import { ClosedSession } from "./ClosedSession";
import { Notifications } from "./ui/Notifications";

export function Providers({ children }: { children: ReactNode }) {
  const [client] = useState(() => new QueryClient({ defaultOptions: { queries: { retry: 2, staleTime: 30_000 } } }));
  return <QueryClientProvider client={client}>{children}<Notifications /><ClosedSession /></QueryClientProvider>;
}
