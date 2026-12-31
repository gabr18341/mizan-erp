import type { Locale } from "./dictionaries";

/** Text of the floating WhatsApp button, its chat panel and the scroll preview that peeks out of it. */
export type FabStrings = {
  /** Accessible name of the button while the panel is closed. */
  open: string;
  /** Accessible name of the close button in the panel. */
  close: string;
  /** Panel header. */
  team: string;
  status: string;
  /** Greeting bubbles in the panel. */
  hi: string;
  shot: string;
  shotAlt: string;
  ask: string;
  /** Label above the quick replies. */
  quick: string;
  /** Quick replies: what the button says, and the message it pre-fills in WhatsApp. */
  replies: { label: string; text: string }[];
  /** Main button and the line under it. */
  cta: string;
  note: string;
  /** The preview that fills while the visitor scrolls through the WhatsApp section. */
  peekName: string;
  peekMsg: string;
  peekCard: string;
  peekCta: string;
  /** Accessible name of the preview's close button. */
  peekClose: string;
};

export const fab: Record<Locale, FabStrings> = {
  ar: {
    open: "تواصل معنا على واتساب",
    close: "إغلاق نافذة المحادثة",
    team: "فريق ميزان",
    status: "واتساب المبيعات · نرد في أوقات العمل",
    hi: "أهلاً بك في ميزان. كيف نخدم تجارتك اليوم؟",
    shot: "هكذا تصل فواتيرك إلى عملائك:",
    shotAlt: "شاشة الفواتير في ميزان",
    ask: "اختر سؤالك أو اكتب لنا مباشرة.",
    quick: "أسئلة سريعة",
    replies: [
      { label: "أريد تجربة مجانية 14 يوماً", text: "مرحباً، أريد تفعيل التجربة المجانية لميزان لمدة 14 يوماً." },
      { label: "ما أسعار الباقات؟", text: "مرحباً، أريد معرفة أسعار باقات ميزان وما تشمله كل باقة." },
      { label: "أريد عرضاً لنقطة البيع", text: "مرحباً، أريد عرضاً توضيحياً لنقطة البيع في ميزان وكيف تعمل بلا إنترنت." },
    ],
    cta: "ابدأ المحادثة على واتساب",
    note: "يفتح واتساب برسالة جاهزة، ويمكنك تعديلها قبل الإرسال.",
    peekName: "فريق ميزان",
    peekMsg: "فاتورتك جاهزة، اضغط لفتحها.",
    peekCard: "INV-000123 · SDG 85,000",
    peekCta: "جرّبها معنا على واتساب",
    peekClose: "إغلاق الرسالة المصغّرة",
  },
  en: {
    open: "Chat with us on WhatsApp",
    close: "Close the chat window",
    team: "Mizan team",
    status: "Sales WhatsApp · we reply in working hours",
    hi: "Welcome to Mizan. How can we help your business today?",
    shot: "This is how your invoices reach your customers:",
    shotAlt: "The Mizan invoices screen",
    ask: "Pick a question, or write to us directly.",
    quick: "Quick questions",
    replies: [
      { label: "Start a 14-day free trial", text: "Hello, I would like to start the 14-day free trial of Mizan." },
      { label: "What do the plans cost?", text: "Hello, I would like to know the Mizan plan prices and what each plan includes." },
      { label: "Show me the point of sale", text: "Hello, I would like a demo of the Mizan point of sale and how it works offline." },
    ],
    cta: "Start the chat on WhatsApp",
    note: "Opens WhatsApp with a ready message you can edit before sending.",
    peekName: "Mizan team",
    peekMsg: "Your invoice is ready, tap to open it.",
    peekCard: "INV-000123 · SDG 85,000",
    peekCta: "Try it with us on WhatsApp",
    peekClose: "Close the message preview",
  },
};
