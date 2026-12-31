import { describe, expect, it } from "vitest";

import { parseCalendarDate } from "@/lib/domain/hebrew-calendar";

import { balanceOf, fromHundredths, outstandingTotal, toHundredths } from "./balance";

const today = parseCalendarDate("2026-05-10");
const ils = (amount: string) => ({ amount, currency: "ILS" });
const pay = (amount: string, paidAt = "2026-05-01", currency = "ILS") => ({
  amount: { amount, currency },
  paidAt: parseCalendarDate(paidAt),
});
const balance = (
  agreedPrice: string | null,
  payments: ReturnType<typeof pay>[],
  status: Parameters<typeof balanceOf>[0]["status"] = "active",
) => balanceOf({ status, agreedPrice, currency: "ILS", payments, today });

describe("hundredths", () => {
  it.each([["0", 0n], ["0.05", 5n], ["2400.5", 240050n], ["99999999.99", 9999999999n]])(
    "%s",
    (text, value) => expect(toHundredths(text)).toBe(value),
  );
  it("round-trips past what a double can hold", () => {
    expect(fromHundredths(toHundredths("90071992547409.93"))).toBe("90071992547409.93");
    expect(fromHundredths(5n)).toBe("0.05");
  });
  it.each(["", "-1", "1.234", "1e3", "1,200"])("rejects %j", (text) => {
    expect(() => toHundredths(text)).toThrow(RangeError);
  });
});

describe("balanceOf", () => {
  it.each([
    ["nothing paid", "300", [], { state: "open", agreedPrice: ils("300.00"), outstanding: ils("300.00") }],
    ["several payments", "0.40", [pay("0.10"), pay("0.20")], { state: "open", agreedPrice: ils("0.40"), outstanding: ils("0.10") }],
    ["paid in full", "0.30", [pay("0.10"), pay("0.20")], { state: "settled", agreedPrice: ils("0.30") }],
    ["overpaid", "100", [pay("60"), pay("60.01")], { state: "overpaid", agreedPrice: ils("100.00"), overpaidBy: ils("20.01") }],
    ["agreed to be free", "0", [], { state: "settled", agreedPrice: ils("0.00") }],
    ["no agreed price", null, [pay("50")], { state: "no_agreed_price" }],
  ] as const)("%s", (_name, price, payments, debt) => {
    expect(balance(price, [...payments]).debt).toEqual(debt);
  });

  it("a payment counts from its date, not before", () => {
    expect(balance("100", [pay("100", "2026-05-10")]).debt.state).toBe("settled");
    expect(balance("100", [pay("100", "2026-05-11")])).toMatchObject({
      debt: { state: "open", outstanding: ils("100.00") },
      paid: ils("0.00"),
      postDated: ils("100.00"),
    });
  });

  it("another currency is counted, never netted", () => {
    expect(balance("100", [pay("100", "2026-05-01", "USD"), pay("9", "2026-06-01", "USD")])).toEqual({
      debt: { state: "open", agreedPrice: ils("100.00"), outstanding: ils("100.00") },
      paid: ils("0.00"),
      postDated: ils("0.00"),
      otherCurrencyPaymentCount: 1,
    });
  });

  it.each(["draft", "cancelled"] as const)("a %s course owes nothing but keeps what was paid", (status) => {
    expect(balance("100", [pay("30")], status)).toMatchObject({
      debt: { state: "not_due", agreedPrice: ils("100.00") },
      paid: ils("30.00"),
    });
  });
});

it("outstandingTotal sums open debts only; an overpayment offsets nothing", () => {
  const debts = [balance("0.10", []), balance("0.20", []), balance("1", [pay("5")]), balance(null, [])];
  expect(outstandingTotal(debts.map((b) => b.debt), "ILS")).toEqual(ils("0.30"));
});
