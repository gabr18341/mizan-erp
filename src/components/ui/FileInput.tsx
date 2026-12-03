"use client";

import { useId, useSyncExternalStore } from "react";
import type { ChangeEvent } from "react";

/**
 * A file chooser in the app's own language: the browser's English "Choose file / No file chosen" is hidden and replaced by
 * `buttonLabel` and `statusText`. It is disabled until the page is interactive (a file chosen earlier would be lost); `loadingHint`
 * explains why while it waits. `onFile` gets the file and the input's value is cleared so the same file can be chosen again.
 */
export function FileInput({ label, buttonLabel, statusText, statusTestId, loadingHint, accept, disabled, onFile }: {
  label: string; buttonLabel: string; statusText: string; statusTestId?: string; loadingHint: string; accept?: string; disabled?: boolean; onFile: (file: File) => void;
}) {
  const id = useId();
  const ready = useSyncExternalStore(() => () => {}, () => true, () => false);
  const off = !ready || disabled === true;
  function onChange(e: ChangeEvent<HTMLInputElement>) {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (file) onFile(file);
  }
  return (
    <div className="mz-field">
      <label className="mz-field__label" htmlFor={id}>{label}</label>
      <div className="mz-row">
        <input id={id} type="file" className="mz-file-native" accept={accept} onChange={onChange} disabled={off} />
        <label htmlFor={id} className={`mz-btn${off ? " is-disabled" : ""}`}>{buttonLabel}</label>
        <span className="mz-meta" data-testid={statusTestId}>{statusText}</span>
      </div>
      {!ready ? <span className="mz-field__hint">{loadingHint}</span> : null}
    </div>
  );
}
