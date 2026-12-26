// `mizan/messages` (T014-2; the owner's table in src/components/ui/README.md): what an operation did or refused is said by the notification
// centre, never by a banner at the top of a form the person has scrolled away from. Refused in feature and page code:
//  - Alert or Banner in the success or error tone, also when the tone is worked out (useNotify, ErrorAlert, FieldError; PageState for what the page itself is)
//  - the notification centre's inside (notify-store, Raised, Notifications): the app imports useNotify and ErrorAlert only
const NAMES = /^(Alert|Banner)$/;
const INSIDE = /(^|\/)ui\/(notify-store|Raised|Notifications)$/;
const TONES = /^(success|error)$/;

/** Can this expression be the success or the error tone? A name or a member (`n.tone`) can be anything. */
function mayBe(node) {
  switch (node?.type) {
    case "Literal": return TONES.test(String(node.value));
    case "TemplateLiteral": return node.expressions.length > 0 || TONES.test(node.quasis[0].value.cooked ?? "");
    case "ConditionalExpression": return mayBe(node.consequent) || mayBe(node.alternate);
    case "LogicalExpression": return mayBe(node.left) || mayBe(node.right);
    case "TSAsExpression": case "TSNonNullExpression": case "TSSatisfiesExpression": return mayBe(node.expression);
    default: return !!node;
  }
}

export const messages = {
  meta: {
    type: "problem", schema: [],
    messages: {
      tone: "What an operation did or refused is said by useNotify() or ErrorAlert, a wrong group of fields by FieldError; what the page itself is, by PageState (src/components/ui/README.md, Messages).",
      inside: "Import useNotify (src/lib/hooks) or ErrorAlert, WarningAlert and FieldError (src/components/ui/Alert), not the inside of the notification centre.",
    },
  },
  create(context) {
    // the local names of Alert and Banner, aliases too
    const drawn = new Set();
    return {
      ImportDeclaration(node) {
        if (typeof node.source.value === "string" && INSIDE.test(node.source.value)) context.report({ node, messageId: "inside" });
        for (const s of node.specifiers) if (s.type === "ImportSpecifier" && NAMES.test(s.imported.name)) drawn.add(s.local.name);
      },
      JSXOpeningElement(node) {
        if (node.name.type !== "JSXIdentifier" || !drawn.has(node.name.name)) return;
        for (const a of node.attributes) {
          if (a.type === "JSXSpreadAttribute") { context.report({ node: a, messageId: "tone" }); continue; }
          if (a.name.name !== "tone") continue;
          const tone = a.value?.type === "JSXExpressionContainer" ? a.value.expression : a.value;
          if (mayBe(tone)) context.report({ node: a, messageId: "tone" });
        }
      },
    };
  },
};
