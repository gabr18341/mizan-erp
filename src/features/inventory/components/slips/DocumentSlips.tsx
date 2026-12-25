// «الأذون المخزنية» inside a document's page (T011): what it moved, a line for each warehouse and direction, each with its slip and its paper. A server
// component of links only, so the document's page carries no more code for it.
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { NoPrint, Row, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { List, ListItem } from "@/components/ui/List";
import { Tag } from "@/components/ui/Tag";
import { Heading, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { slipHref, slipPrintHref } from "@/lib/inventory/slips";
import type { SlipRow } from "@/types/slip";
import { KindBadge, slipWords } from "./slip-words";

export async function DocumentSlips({ companyId, branch, slips }: { companyId: string; branch: string | null; slips: SlipRow[] }) {
  if (slips.length === 0) return null;
  const w = await slipWords();
  return (
    <NoPrint>
      <Card>
        <Stack>
          <Heading id="document-slips">{w.t("title")}</Heading>
          <List>
            {slips.map((s) => (
              <ListItem key={s.id}>
                <Row>
                  <KindBadge slip={s} w={w} />
                  <Link href={hrefWithBranch(slipHref(companyId, s.id), branch)}>{w.warehouse(s)}</Link>
                  {s.reversal ? <Tag>{w.t("reversal")}</Tag> : null}
                  <Text as="span" variant="meta">{w.t("itemCount", { count: s.items })}</Text>
                  <Button icon="print" href={hrefWithBranch(slipPrintHref(companyId, s.id), branch)}>{w.t("print")}</Button>
                </Row>
              </ListItem>
            ))}
          </List>
        </Stack>
      </Card>
    </NoPrint>
  );
}
