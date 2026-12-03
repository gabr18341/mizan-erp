import type { FormEvent, ReactNode } from "react";

/** A form that is validated by the server (noValidate) and lays its children out as a stack. */
export function Form({ onSubmit, gap = "md", children }: { onSubmit: (e: FormEvent<HTMLFormElement>) => void; gap?: "md" | "lg"; children: ReactNode }) {
  return <form onSubmit={onSubmit} className={`mz-stack${gap === "lg" ? " mz-stack--lg" : ""}`} noValidate>{children}</form>;
}
