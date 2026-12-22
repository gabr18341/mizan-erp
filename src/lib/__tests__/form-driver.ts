// Presses the fields of a form component in a unit test, without a browser (the suite has no DOM): it runs ONE function component with a
// state of its own and reads the elements it returns. The children are not run, so a field is found by the props the form gave it.
import * as React from "react";
import type { FunctionComponent, ReactElement, ReactNode } from "react";

type Props = Record<string, unknown>;
type El = ReactElement<Props>;
const internals = (React as unknown as Record<string, { H: unknown }>).__CLIENT_INTERNALS_DO_NOT_USE_OR_WARN_USERS_THEY_CANNOT_UPGRADE;
const isEl = (n: unknown): n is El => React.isValidElement(n);

/** Every element of what a component returned, table cells included. */
export function* walk(n: ReactNode): Generator<El> {
  if (Array.isArray(n)) { for (const c of n) yield* walk(c as ReactNode); return; }
  if (!isEl(n)) return;
  yield n;
  const { children, columns, rows } = n.props as { children?: ReactNode; columns?: { cell: (r: unknown) => ReactNode }[]; rows?: unknown[] };
  // a DataTable draws its cells from functions
  if (columns && rows) for (const r of rows) for (const c of columns) yield* walk(c.cell(r));
  if (typeof children !== "function") yield* walk(children);
}

/** `element`: the form, wrapped in FreshForm or not. */
export function driveForm(element: ReactElement) {
  // the exported form is <FreshForm><Body {...props} /></FreshForm>: Body is what holds the state
  let el = element as El;
  if ((el.type as FunctionComponent).toString().includes("FreshForm")) {
    const wrapped = (el.type as (p: Props) => El)(el.props);
    el = wrapped.props.children as El;
  }
  const Body = el.type as (p: Props) => ReactNode;
  let props = el.props;
  const slots: unknown[] = [];
  let at = 0;
  let rendering = false;
  let again = false; // a state set while rendering: React runs the body again before anything is shown
  const slot = <T,>(init: () => T): [T, (v: T) => void] => {
    const i = at++;
    if (!(i in slots)) slots[i] = init();
    return [slots[i] as T, (v) => { if (rendering && !Object.is(slots[i], v)) again = true; slots[i] = v; }];
  };
  const hooks: Record<string, unknown> = {
    useState: (init: unknown) => {
      const [v, write] = slot(() => (typeof init === "function" ? (init as () => unknown)() : init));
      const i = at - 1;
      return [v, (next: unknown) => write(typeof next === "function" ? (next as (p: unknown) => unknown)(slots[i]) : next)];
    },
    useRef: (v: unknown) => slot(() => ({ current: v }))[0],
    useContext: (c: { _currentValue: unknown }) => c._currentValue,
    useSyncExternalStore: (_s: unknown, get: () => unknown) => get(),
    useTransition: () => [false, (f: () => void) => f()],
    useMemo: (f: () => unknown) => f(), useCallback: (f: unknown) => f, useId: () => "id",
    useEffect: () => {}, useLayoutEffect: () => {}, useDebugValue: () => {},
  };
  const render = (): El[] => {
    const before = internals.H;
    internals.H = hooks;
    rendering = true;
    try {
      for (let n = 0; n < 10; n++) {
        at = 0;
        again = false;
        const out = Body(props);
        if (!again) return [...walk(out)];
      }
      throw new Error("the form sets its state on every render");
    } finally { rendering = false; internals.H = before; }
  };
  const field = (label: string, n = 0): Props => {
    const found = render().filter((e) => typeof e.props.label === "string" && e.props.label === label && "onChange" in e.props);
    if (!found[n]) throw new Error(`no field «${label}» (${n})`);
    return found[n].props;
  };
  return {
    value: (label: string, n = 0) => field(label, n).value,
    /** a change of the field: an event for an input, the value itself for a SearchSelect */
    change(label: string, value: string, how: "event" | "value" = "event", n = 0) {
      (field(label, n).onChange as (v: unknown) => void)(how === "value" ? value : { target: { value } });
    },
    /** what the page passes again: the shell's branch changed under the kept-alive form */
    reprops(next: Props) { props = { ...props, ...next }; },
    async submit() {
      const form = render().find((e) => "onSubmit" in e.props);
      await (form!.props.onSubmit as (e: unknown) => unknown)({ preventDefault() {}, currentTarget: null });
    },
    elements: render,
  };
}
