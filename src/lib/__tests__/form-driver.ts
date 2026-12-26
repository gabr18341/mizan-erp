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

/**
 * `element`: the form, wrapped in FreshForm or not. `effects`: run its effects too (off by default: most reach for the browser). `memo`: keep what
 * useMemo made while its deps are the same, as React does (off by default: a test of the values reads them fresh).
 */
export function driveForm(element: ReactElement, { effects = false, memo = false }: { effects?: boolean; memo?: boolean } = {}) {
  // the exported form is a wrapper that draws <FreshForm><Body {...props} /></FreshForm>: Body is what holds the state. The wrapper may hold a
  // state too: a new `key` on its FreshForm starts the Body over
  const top = element as El;
  const wrapped = (top.type as FunctionComponent).toString().includes("FreshForm");
  let Body = top.type as (p: Props) => ReactNode;
  let props = top.props;
  let given = top.props;
  let key: string | null = null;
  const outer: unknown[] = [];
  let slots: unknown[] = [];
  let at = 0;
  let rendering = false;
  let again = false; // a state set while rendering: React runs the body again before anything is shown
  const slot = <T,>(init: () => T): [T, (v: T) => void] => {
    const i = at++;
    const mine = slots;
    if (!(i in mine)) mine[i] = init();
    return [mine[i] as T, (v) => { if (rendering && !Object.is(mine[i], v)) again = true; mine[i] = v; }];
  };
  const hooks: Record<string, unknown> = {
    useState: (init: unknown) => {
      const [v, write] = slot(() => (typeof init === "function" ? (init as () => unknown)() : init));
      const i = at - 1;
      const mine = slots;
      return [v, (next: unknown) => write(typeof next === "function" ? (next as (p: unknown) => unknown)(mine[i]) : next)];
    },
    useReducer: (reduce: (s: unknown, a: unknown) => unknown, init: unknown) => {
      const [v, write] = slot(() => init);
      const i = at - 1;
      const mine = slots;
      return [v, (a: unknown) => write(reduce(mine[i], a))];
    },
    useRef: (v: unknown) => slot(() => ({ current: v }))[0],
    useContext: (c: { _currentValue: unknown }) => c._currentValue,
    useSyncExternalStore: (_s: unknown, get: () => unknown) => get(),
    useTransition: () => [false, (f: () => void) => f()],
    useMemo: (f: () => unknown, deps?: unknown[]) => {
      if (!memo) return f();
      const kept = slot((): { deps?: unknown[]; value?: unknown } => ({}))[0];
      if (!kept.deps || !deps || deps.some((d, i) => !Object.is(d, kept.deps![i]))) Object.assign(kept, { value: f(), deps });
      return kept.value;
    },
    useCallback: (f: unknown) => f, useEffectEvent: (f: unknown) => f, useId: () => "id",
    useEffect: (run: () => void | (() => void), deps?: unknown[]) => { const i = at; slot(() => null); if (effects) queued.set(i, { run, deps }); },
    useLayoutEffect: () => {}, useDebugValue: () => {},
  };
  const queued = new Map<number, { run: () => void | (() => void); deps?: unknown[] }>();
  const live = new Map<number, { deps?: unknown[]; stop: void | (() => void) }>();
  /** As React does after a render: the cleanups of the effects whose deps changed, then those effects. */
  const flush = () => {
    const due = [...queued].filter(([i, q]) => { const was = live.get(i); return !was || !q.deps || !was.deps || q.deps.some((d, k) => !Object.is(d, was.deps![k])); });
    queued.clear();
    for (const [i] of due) live.get(i)?.stop?.();
    for (const [i, q] of due) live.set(i, { deps: q.deps, stop: q.run() });
  };
  const stop = () => { for (const l of live.values()) l.stop?.(); live.clear(); };
  const wrap = () => {
    const inner = slots;
    slots = outer;
    at = 0;
    const fresh = (top.type as (p: Props) => El)(given);
    slots = inner;
    if (fresh.key !== key && key !== null) { stop(); slots = []; }
    key = fresh.key;
    const body = fresh.props.children as El;
    Body = body.type as (p: Props) => ReactNode;
    props = body.props;
  };
  const render = (): El[] => {
    const before = internals.H;
    internals.H = hooks;
    rendering = true;
    try {
      if (wrapped) wrap();
      for (let n = 0; n < 10; n++) {
        at = 0;
        again = false;
        const out = Body(props);
        if (again) continue;
        const shown = [...walk(out)];
        rendering = false;
        flush();
        return shown;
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
    reprops(next: Props) { given = { ...given, ...next }; if (!wrapped) props = given; },
    /** the page is hidden or left: every effect's cleanup */
    unmount: stop,
    async submit() {
      const form = render().find((e) => "onSubmit" in e.props);
      await (form!.props.onSubmit as (e: unknown) => unknown)({ preventDefault() {}, currentTarget: null });
    },
    elements: render,
  };
}
