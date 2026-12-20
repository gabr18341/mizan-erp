import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";
import { FreshForm, useFormCreated } from "../FreshForm";
import { FRESH_START, markCreated, shownAgain } from "../fresh-form-model";

// T007 T7-F fix round 1: the invariants of FreshForm. The repo's unit tests run without a DOM (environment "node"), so the rule is the
// pure model FreshForm runs in its layout effect, and the component itself is rendered on the server.
describe("FreshForm: a «new» form starts over only after it created its record", () => {
  const mount = () => shownAgain(FRESH_START);
  const hideShow = shownAgain; // Activity runs the layout effect again when the hidden page is shown

  it("the mount is generation 0, and a page hidden and shown again without a create is NOT rebuilt (a draft in progress is kept)", () => {
    const s = hideShow(hideShow(mount()));
    expect(s.generation).toBe(0);
  });

  it("after a create, the next showing rebuilds the form once (a new key: every state, the request id included, starts over)", () => {
    const shown = hideShow(markCreated(mount()));
    expect(shown.generation).toBe(1);
    expect(shown.created).toBe(false);
    // shown again later without another create: kept as it is now
    expect(hideShow(shown).generation).toBe(1);
  });

  it("a create noted before the first showing does not count as a later visit (the mount is never a rebuild)", () => {
    expect(shownAgain(markCreated(FRESH_START)).generation).toBe(0);
  });

  it("each create rebuilds once more on its own next showing", () => {
    let s = mount();
    for (let n = 1; n <= 3; n += 1) {
      s = hideShow(markCreated(s));
      expect(s.generation).toBe(n);
    }
  });

  it("renders its form, and useFormCreated outside a FreshForm is a harmless no-op", () => {
    function Probe() {
      const created = useFormCreated();
      created();
      return createElement("form", { "data-testid": "probe" }, "نموذج");
    }
    expect(renderToStaticMarkup(createElement(FreshForm, null, createElement(Probe)))).toBe('<form data-testid="probe">نموذج</form>');
    expect(renderToStaticMarkup(createElement(Probe))).toBe('<form data-testid="probe">نموذج</form>');
  });
});
