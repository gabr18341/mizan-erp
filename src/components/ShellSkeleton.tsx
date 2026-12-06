import { BrandLoader } from "./Loaders";

/** While the company shell streams in: the top bar's place (no layout shift) and the Mizan scale weighing in the middle. */
export function ShellSkeleton() {
  return (
    <div className="mz-shell" aria-busy="true">
      <div className="mz-top" />
      <main className="mz-main">
        <BrandLoader />
      </main>
    </div>
  );
}
