"use client";

import { useId, useRef, useState, useSyncExternalStore } from "react";
import type { ChangeEvent, DragEvent } from "react";
import { Icon } from "./Icon";

/** The sentences of the drop zone: useUiMessages().file. */
export type FileMessages = {
  /** "اسحب الملف وأفلته هنا" */
  drop: string;
  /** "أو" before the choose button */
  or: string;
  /** Shown while a file is dragged over the zone: "أفلت الملف لإرفاقه" */
  release: string;
  /** A dropped file whose type is not in `accept`. */
  wrongType: string;
  /** More than one file dropped where one is taken. */
  oneFile: string;
};

/**
 * Whether `file` is one of the types in an `accept` list (".csv,.xlsx", "image/*", "application/pdf"). The browser's chooser
 * filters by `accept` itself; a dropped file is not filtered, so it is checked here. No `accept` takes every file.
 */
export function acceptsFile(file: { name: string; type: string }, accept?: string): boolean {
  const kinds = (accept ?? "").split(",").map((k) => k.trim().toLowerCase()).filter(Boolean);
  if (kinds.length === 0) return true;
  const name = file.name.toLowerCase();
  const type = file.type.toLowerCase();
  return kinds.some((k) => (k.startsWith(".") ? name.endsWith(k) : k.endsWith("/*") ? type.startsWith(k.slice(0, -1)) : type === k));
}

/**
 * A file chooser in the app's own language with a drop zone: a file can be dragged onto it or chosen with the button (the whole
 * zone opens the chooser; on a phone the button is what people tap). The browser's English "Choose file / No file chosen" is hidden
 * and replaced by `buttonLabel` and `statusText`. A dropped file of another type, or several files, is refused with a message under
 * the zone and `onFile` is not called. It is disabled until the page is interactive (a file chosen earlier would be lost);
 * `loadingHint` explains why while it waits. `onFile` gets the file and the input's value is cleared so the same file can be chosen
 * again. `acceptHint` says what is accepted ("صورة PNG أو JPG، 2 ميغابايت على الأكثر").
 */
export function FileInput({ label, buttonLabel, statusText, statusTestId, loadingHint, accept, acceptHint, disabled, messages, onFile }: {
  label: string; buttonLabel: string; statusText: string; statusTestId?: string; loadingHint: string; accept?: string; acceptHint?: string;
  disabled?: boolean; messages: FileMessages; onFile: (file: File) => void;
}) {
  const id = useId();
  const ready = useSyncExternalStore(() => () => {}, () => true, () => false);
  const off = !ready || disabled === true;
  const [over, setOver] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const depth = useRef(0); // dragenter/leave fire for every child; the zone is "over" until the count returns to 0

  function take(file: File | undefined) {
    if (!file) return;
    setProblem(null);
    onFile(file);
  }
  function onChange(e: ChangeEvent<HTMLInputElement>) {
    const file = e.target.files?.[0];
    e.target.value = "";
    take(file);
  }
  function hasFiles(e: DragEvent) {
    return Array.from(e.dataTransfer?.types ?? []).includes("Files");
  }
  function onDragEnter(e: DragEvent<HTMLLabelElement>) {
    if (off || !hasFiles(e)) return;
    e.preventDefault();
    depth.current += 1;
    setOver(true);
  }
  function onDragOver(e: DragEvent<HTMLLabelElement>) {
    if (off || !hasFiles(e)) return;
    e.preventDefault(); // without this the browser opens the file instead of dropping it here
    e.dataTransfer.dropEffect = "copy";
  }
  function onDragLeave() {
    if (off) return;
    depth.current = Math.max(0, depth.current - 1);
    if (depth.current === 0) setOver(false);
  }
  function onDrop(e: DragEvent<HTMLLabelElement>) {
    if (off || !hasFiles(e)) return;
    e.preventDefault();
    depth.current = 0;
    setOver(false);
    const files = Array.from(e.dataTransfer.files);
    if (files.length > 1) { setProblem(messages.oneFile); return; }
    const file = files[0];
    if (file && !acceptsFile(file, accept)) { setProblem(messages.wrongType); return; }
    take(file);
  }

  const cls = ["mz-drop", over ? "is-over" : "", off ? "is-disabled" : "", problem ? "is-bad" : "", statusText ? "has-file" : ""].filter(Boolean).join(" ");
  const noteId = `${id}-note`;
  return (
    <div className="mz-field">
      <label className="mz-field__label" htmlFor={id} id={`${id}-label`}>{label}</label>
      <input id={id} type="file" className="mz-file-native" accept={accept} onChange={onChange} disabled={off} aria-labelledby={`${id}-label ${id}-btn`}
        aria-describedby={acceptHint || problem ? noteId : undefined} aria-invalid={problem ? true : undefined} />
      {/* the whole zone opens the chooser and takes a dropped file; the input keeps the field's own name */}
      <label htmlFor={id} className={cls} onDragEnter={onDragEnter} onDragOver={onDragOver} onDragLeave={onDragLeave} onDrop={onDrop}>
        <span className="mz-drop__icon" aria-hidden="true"><Icon name="upload" size="lg" /></span>
        <span className="mz-drop__text">
          <span className="mz-drop__lead">{over ? messages.release : messages.drop}</span>
          <span className="mz-drop__or">
            {messages.or} <span id={`${id}-btn`} className={`mz-btn mz-drop__btn${off ? " is-disabled" : ""}`}>{buttonLabel}</span>
          </span>
        </span>
      </label>
      <p className="mz-drop__status mz-meta" role="status" aria-live="polite" data-testid={statusTestId}>
        {statusText ? <><Icon name="fileIn" size="sm" /><span>{statusText}</span></> : null}
      </p>
      {problem ? <span id={noteId} className="mz-field__hint mz-drop__problem" role="alert">{problem}</span>
        : acceptHint ? <span id={noteId} className="mz-field__hint">{acceptHint}</span> : null}
      {!ready ? <span className="mz-field__hint">{loadingHint}</span> : null}
    </div>
  );
}
