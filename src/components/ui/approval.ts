/**
 * Runs the approval and always clears the typed PIN afterwards, whether `onApprove` succeeds, throws or rejects. The error is not
 * rethrown (the caller shows it through its own `error` prop); the result says whether the approval ran without throwing.
 */
export async function runApproval(pin: string, onApprove: (pin: string) => void | Promise<unknown>, clear: () => void): Promise<boolean> {
  try {
    await onApprove(pin);
    return true;
  } catch {
    return false;
  } finally {
    clear();
  }
}
