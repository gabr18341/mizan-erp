"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { Banner } from "@/components/ui/Banner";
import { List, ListItem } from "@/components/ui/List";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { money } from "@/pos/print/receipt-core";
import type { Terminal, TerminalStatus } from "@/pos/terminal";
import { useMemberLabel } from "./member-label";

/**
 * Another cashier's drawer movements parked on this device (N4b round 2, I-N1): their shift never reached the server, so they wait for that
 * cashier's own session (they post under that cashier) and stop nobody. Listed with owner and amount, and what to do: nothing, but keep this
 * device's data until that cashier signs in here.
 */
export function ParkedMovements({ terminal, status }: { terminal: Terminal; status: TerminalStatus }) {
  const t = useTranslations("pos.parked");
  const label = useMemberLabel();
  const [names, setNames] = useState<Record<string, string>>({});
  const owners = [...new Set(status.parked.map((p) => p.owner).filter((o): o is string => !!o))].join(",");
  useEffect(() => {
    void (async () => {
      const out: Record<string, string> = {};
      for (const id of owners ? owners.split(",") : []) {
        const u = await terminal.db.users.get(id);
        if (u) out[id] = label(u);
      }
      setNames(out);
    })();
  }, [terminal, owners, status.dataVersion, label]);
  if (status.parked.length === 0) return null;
  const who = (o: string | null) => (o && names[o]) || t("unknown");
  return (
    <Banner tone="info">
      <Stack>
        <List>
          {status.parked.map((p, i) => (
            <ListItem key={i}>{t("line", { name: who(p.owner), kind: t(p.kind), amount: money(p.amount) })}</ListItem>
          ))}
        </List>
        <Text variant="meta">{t("what")}</Text>
      </Stack>
    </Banner>
  );
}
