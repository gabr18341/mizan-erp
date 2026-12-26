// `mizan/messages` (T014-2; the owner's table in src/components/ui/README.md): what an operation did or refused is said by the notification
// centre, never by a banner at the top of a form the person has scrolled away from. Refused in feature and page code:
//  - Alert or Banner in the success or error tone, also when the tone is worked out (useNotify, ErrorAlert, FieldError; PageState for what the page itself is),
//    and any way round it: the component under another name, a namespace import, handed on as a value or exported again
//  - the notification centre's inside (notify-store, Raised, Notifications): the app imports useNotify and ErrorAlert only (static, dynamic and `export from`)
//  - a sentence of failure drawn as plain text: <Text>{error}</Text>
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

const DRAWS = /(^|\/)ui\/(Alert|Banner)$/;
const FAILURE = /^(\w*[eE]rror|problem|refusal|refused|failure)$/;
const TEXT = /^(Text|p|span|div)$/;
const SAYS = /^(PageState|Alert|Banner|FieldError|WarningAlert)$/;
const from = (node) => (typeof node?.value === "string" ? node.value : "");

export const messages = {
  meta: {
    type: "problem", schema: [],
    messages: {
      tone: "What an operation did or refused is said by useNotify() or ErrorAlert, a wrong group of fields by FieldError; what the page itself is, by PageState (src/components/ui/README.md, Messages).",
      inside: "Import useNotify (src/lib/hooks) or ErrorAlert, WarningAlert and FieldError (src/components/ui/Alert), not the inside of the notification centre.",
      roundabout: "Import Alert and Banner by name and draw them as such: under another name their tone is not checked.",
      plain: "A failure drawn as plain text is missed: ErrorAlert, the `error` of its field, or FieldError.",
    },
  },
  create(context) {
    // the local names of Alert and Banner, aliases too
    const drawn = new Set();
    const again = (node) => {
      if (INSIDE.test(from(node.source))) context.report({ node, messageId: "inside" });
      else if (DRAWS.test(from(node.source))) context.report({ node, messageId: "roundabout" });
    };
    return {
      ImportDeclaration(node) {
        if (INSIDE.test(from(node.source))) context.report({ node, messageId: "inside" });
        for (const s of node.specifiers) {
          if (s.type === "ImportSpecifier" && NAMES.test(s.imported.name)) drawn.add(s.local.name);
          if (s.type === "ImportNamespaceSpecifier" && DRAWS.test(from(node.source))) context.report({ node: s, messageId: "roundabout" });
        }
      },
      ImportExpression: again,
      ExportNamedDeclaration: again,
      ExportAllDeclaration: again,
      Identifier(node) {
        if (drawn.has(node.name) && node.parent.type !== "ImportSpecifier" && !(node.parent.type === "MemberExpression" && node.parent.property === node)
          && !(node.parent.type === "Property" && node.parent.key === node && !node.parent.shorthand)) context.report({ node, messageId: "roundabout" });
      },
      JSXExpressionContainer(node) {
        const e = node.expression;
        const name = e.type === "Identifier" ? e.name : e.type === "MemberExpression" && !e.computed ? (FAILURE.test(e.property.name) ? e.property.name : e.object.name) : "";
        const el = node.parent.type === "JSXElement" ? node.parent.openingElement : null;
        // a field's own sentence (role="alert" beside its control) and the text inside a banner are said already
        const said = el?.attributes.some((a) => a.type === "JSXAttribute" && a.name.name === "role") || context.sourceCode.getAncestors(node).some((n) => n.type === "JSXElement" && SAYS.test(n.openingElement.name.name));
        if (name && FAILURE.test(name) && el?.name.type === "JSXIdentifier" && TEXT.test(el.name.name) && !said) context.report({ node, messageId: "plain" });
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
