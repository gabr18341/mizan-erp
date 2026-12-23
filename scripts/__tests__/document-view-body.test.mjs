// 20270122000013 moves the body of public_document_view into private.document_view_build. It must be, byte for byte, the body of
// 20270122000012 from the first document type to the end, with the link's three columns named as the builder's arguments.
import assert from "node:assert/strict";
import fs from "node:fs";
import { test } from "node:test";

const read = (f) => fs.readFileSync(new URL(`../../supabase/migrations/${f}`, import.meta.url), "utf8");
const part = (text) => {
  const from = text.search(/^ {2}if (v_link\.document_type|p_type) = 'sales_invoice' then$/m);
  const end = "\n  return v_out;\nend $$;";
  assert.ok(from > 0 && text.indexOf(end, from) > 0);
  return text.slice(from, text.indexOf(end, from) + end.length);
};

test("the builder's body is the released one, moved", () => {
  const was = part(read("20270122000012_share_customer_contact.sql"))
    .replaceAll("v_link.company_id", "p_company").replaceAll("v_link.document_type", "p_type").replaceAll("v_link.document_id", "p_id");
  assert.equal(part(read("20270122000013_document_view.sql")), was);
});
