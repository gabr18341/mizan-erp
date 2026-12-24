/**
 * An action that answers, one way or the other, within `ms`: a request lost on a dropped line can hang for minutes, and a form that waits for it stays off.
 * The late answer is ignored; what it did stands, so only for an action that may be sent again.
 */
export function withTimeout<I, T>(action: (input: I) => Promise<T>, ms: number): (input: I) => Promise<T> {
  return (input) => new Promise<T>((resolve, reject) => {
    const t = setTimeout(() => reject(new Error("TIMEOUT")), ms);
    action(input).then(resolve, reject).finally(() => clearTimeout(t));
  });
}
