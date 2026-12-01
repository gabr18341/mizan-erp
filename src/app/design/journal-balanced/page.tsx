import { JournalPreview } from "../JournalPreview";
import { sampleDraftBalanced } from "../accounting-sample";

/** Journal editor, balanced: «رحّل القيد» is enabled. */
export default function JournalBalancedPreview() {
  return <JournalPreview entry={sampleDraftBalanced} />;
}
