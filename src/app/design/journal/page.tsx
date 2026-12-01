import { JournalPreview } from "../JournalPreview";
import { sampleDraftUnbalanced } from "../accounting-sample";

/** Journal editor, unbalanced: the difference shows and «رحّل القيد» is disabled. */
export default function JournalUnbalancedPreview() {
  return <JournalPreview entry={sampleDraftUnbalanced} />;
}
