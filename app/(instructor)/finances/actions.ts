"use server";

import { revalidatePath } from "next/cache";

import { recordPayment, type NewPaymentField } from "@/lib/data/payments";

export type RecordPaymentState =
  | { readonly status: "idle" }
  | { readonly status: "saved" }
  /** Which of her own fields to correct. */
  | { readonly status: "invalid"; readonly fields: readonly NewPaymentField[] };

/**
 * Records a payment from a form (F1), for `useActionState`. Field names are
 * those of `NewPayment`.
 *
 * A Server Action is a public endpoint, so nothing here is trusted:
 * `recordPayment` authenticates, validates every field and refuses a course
 * that is not hers.
 */
export async function recordPaymentAction(
  _previous: RecordPaymentState,
  form: FormData,
): Promise<RecordPaymentState> {
  const text = (name: string): string => {
    const v = form.get(name);
    return typeof v === "string" ? v.trim() : "";
  };

  const result = await recordPayment({
    courseId: text("courseId"),
    amount: text("amount"),
    method: text("method"),
    payer: text("payer"),
    paidAt: text("paidAt"),
    receiptNumber: text("receiptNumber"),
  });
  if (!result.ok) {
    return { status: "invalid", fields: "invalid" in result ? result.invalid : [] };
  }

  revalidatePath("/finances");
  revalidatePath("/today");
  revalidatePath("/brides/[id]", "page");
  return { status: "saved" };
}
