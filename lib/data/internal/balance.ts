/**
 * What a course owes. Pure — no I/O, `today` injected.
 *
 * The debt is `course.agreed_price` less its payments (F2), decided here once
 * rather than in each caller. The definition is the one `today_screen`
 * (migration 0004) uses for the headline number, so the detail behind the tap
 * adds up to it; `integration.test.ts` compares the two on the same rows. A
 * change to either is a change to both:
 *
 * * only `active` and `completed` courses can owe;
 * * a course with no agreed price is not a debt of any size, zero included;
 * * a payment dated after `today` (a post-dated cheque) has not been paid yet;
 * * `course.agreed_price` has no currency and is read in the instructor's; a
 *   payment in another currency is counted, never netted.
 *
 * Arithmetic is on `bigint` hundredths — the scale of `numeric(10,2)`. No
 * value passes through a JS number at any step.
 */

import type { CalendarDate } from "@/lib/domain/hebrew-calendar";

import type { Money } from "./values";

const DECIMAL = /^(\d+)(?:\.(\d{1,2}))?$/;

/** `"2400.5"` → `240050n`. The caller has already parsed it as a decimal. */
export function toHundredths(decimal: string): bigint {
  const m = DECIMAL.exec(decimal);
  if (!m) throw new RangeError("Not a non-negative decimal with at most two fraction digits.");
  return BigInt(m[1]!) * 100n + BigInt((m[2] ?? "").padEnd(2, "0"));
}

/** `240050n` → `"2400.50"`. Non-negative: every amount shown is a magnitude. */
export function fromHundredths(value: bigint): string {
  if (value < 0n) throw new RangeError("Negative amount.");
  const digits = value.toString().padStart(3, "0");
  return `${digits.slice(0, -2)}.${digits.slice(-2)}`;
}

/** Whether a payment reduces the debt as of `today`, and if not, why. */
export type PaymentStanding = "paid" | "post_dated" | "other_currency";

export function standingOf(
  payment: { readonly amount: Money; readonly paidAt: CalendarDate },
  currency: string,
  today: CalendarDate,
): PaymentStanding {
  // Post-dated first, as in `today_screen`: a future payment is not yet a
  // payment, whatever its currency. ISO dates order lexically.
  if (payment.paidAt > today) return "post_dated";
  return payment.amount.currency === currency ? "paid" : "other_currency";
}

/**
 * A union, not an amount: a caller cannot read `outstanding` without first
 * establishing that there is one.
 */
export type Debt =
  /** Draft or cancelled: nothing is owed, whatever the price says. */
  | { readonly state: "not_due"; readonly agreedPrice: Money | null }
  /** No price was agreed. How much she is owed is unknown — not zero. */
  | { readonly state: "no_agreed_price" }
  | { readonly state: "open"; readonly agreedPrice: Money; readonly outstanding: Money }
  | { readonly state: "settled"; readonly agreedPrice: Money }
  | { readonly state: "overpaid"; readonly agreedPrice: Money; readonly overpaidBy: Money };

export type Balance = {
  readonly debt: Debt;
  /** Everything paid up to today, in the instructor's currency, from any payer. */
  readonly paid: Money;
  /** Recorded, in the instructor's currency, but dated after today. */
  readonly postDated: Money;
  /** Paid, but in another currency, so not part of `paid`. */
  readonly otherCurrencyPaymentCount: number;
};

export function balanceOf(input: {
  readonly status: "draft" | "active" | "completed" | "cancelled";
  /** Decimal string in `currency`, or `null` when none was agreed. */
  readonly agreedPrice: string | null;
  readonly currency: string;
  readonly payments: readonly { readonly amount: Money; readonly paidAt: CalendarDate }[];
  readonly today: CalendarDate;
}): Balance {
  const { status, agreedPrice, currency, payments, today } = input;
  const money = (value: bigint): Money => ({ amount: fromHundredths(value), currency });

  let paid = 0n;
  let postDated = 0n;
  let otherCurrencyPaymentCount = 0;
  for (const p of payments) {
    const standing = standingOf(p, currency, today);
    if (standing === "paid") paid += toHundredths(p.amount.amount);
    else if (standing === "other_currency") otherCurrencyPaymentCount += 1;
    else if (p.amount.currency === currency) postDated += toHundredths(p.amount.amount);
  }

  const price = agreedPrice === null ? null : toHundredths(agreedPrice);
  let debt: Debt;
  if (status !== "active" && status !== "completed") {
    debt = { state: "not_due", agreedPrice: price === null ? null : money(price) };
  } else if (price === null) {
    debt = { state: "no_agreed_price" };
  } else if (price > paid) {
    debt = { state: "open", agreedPrice: money(price), outstanding: money(price - paid) };
  } else if (price === paid) {
    debt = { state: "settled", agreedPrice: money(price) };
  } else {
    debt = { state: "overpaid", agreedPrice: money(price), overpaidBy: money(paid - price) };
  }

  return { debt, paid: money(paid), postDated: money(postDated), otherCurrencyPaymentCount };
}

/** The sum of the open debts. Overpayment on one course never offsets another. */
export function outstandingTotal(debts: readonly Debt[], currency: string): Money {
  const total = debts.reduce(
    (sum, d) => (d.state === "open" ? sum + toHundredths(d.outstanding.amount) : sum),
    0n,
  );
  return { amount: fromHundredths(total), currency };
}
