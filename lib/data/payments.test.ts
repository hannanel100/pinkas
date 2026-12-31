import { beforeEach, describe, expect, it, vi } from "vitest";

import { getCoursePayments, getFinances, recordPayment } from "./payments";
import { FakeClient, TENANT, hasOp, opsOf } from "./testing/fake-client";

const state = vi.hoisted(() => ({ client: undefined as unknown }));
vi.mock("@/lib/supabase/user", () => ({ createUserClient: async () => state.client }));

const BRIDE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const BRIDE2 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaab";
const COURSE = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const COURSE2 = "cccccccc-cccc-4ccc-8ccc-cccccccccccd";
const PAYMENT = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee1";
const PAYMENT2 = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee2";

let fake: FakeClient;
beforeEach(() => {
  fake = new FakeClient();
  state.client = fake;
});

const input = { courseId: COURSE, amount: "1200.50", method: "bit", payer: "family", paidAt: "2026-05-01" };

describe("recordPayment", () => {
  it("writes amount, method, date and payer in her currency, and logs the bride", async () => {
    fake.respond("course", { data: { id: COURSE, bride: { id: BRIDE }, instructor: { currency: "ILS" } } });
    fake.respond("payment", { data: { id: PAYMENT } });
    // An id or tenant smuggled past the types does not ride along.
    const smuggled = { ...input, receiptNumber: " 17 ", id: PAYMENT2, tenantId: BRIDE } as never;
    await expect(recordPayment(smuggled)).resolves.toEqual({ ok: true, value: { id: PAYMENT } });

    const [lookup, insert] = fake.dataQueries;
    expect(hasOp(lookup!, "eq", "tenant_id", TENANT)).toBe(true);
    expect(hasOp(lookup!, "is", "deleted_at", null)).toBe(true);
    expect(hasOp(lookup!, "is", "bride.deleted_at", null)).toBe(true);
    expect(opsOf(insert!, "insert")[0]).toEqual([
      {
        tenant_id: TENANT, course_id: COURSE, amount: "1200.50", currency: "ILS",
        method: "bit", payer: "family", paid_at: "2026-05-01", receipt_number: "17",
      },
    ]);
    expect(fake.accessLogRows).toEqual([
      expect.objectContaining({ bride_id: BRIDE, action: "create", resource: "payment" }),
    ]);
  });

  it("refuses a course that is not hers before any insert, and logs nothing", async () => {
    fake.respond("course", { data: null });
    await expect(recordPayment(input)).resolves.toEqual({ ok: false, invalid: ["courseId"] });
    expect(fake.dataQueries.map((q) => q.table)).toEqual(["course"]);
    expect(fake.accessLogRows).toHaveLength(0);
  });

  it.each([
    ["amount", "0"], ["amount", "0.00"], ["amount", "-5"], ["amount", "1.005"], ["amount", "1,200"],
    ["amount", "1e3"], ["amount", "123456789"], ["amount", 1200.5],
    ["method", "barter"], ["method", "toString"], ["payer", ""], ["payer", undefined],
    ["paidAt", "2026-02-30"], ["paidAt", ""], ["courseId", "nope"],
  ])("rejects %s = %j without touching the database", async (field, value) => {
    await expect(recordPayment({ ...input, [field]: value } as never)).resolves.toEqual({
      ok: false,
      invalid: [field],
    });
    expect(fake.queries).toHaveLength(0);
  });
});

const payment = (id: string, amount: unknown, payer: string, paidAt = "2020-01-01") => ({
  id, amount, currency: "ILS", method: "cash", payer, paid_at: paidAt, receipt_number: null,
});
const course = (id: string, bride: string, price: unknown, payments: unknown[], status = "active") => ({
  id, status, agreed_price: price,
  bride: { id: bride, first_name: "נועה", last_name: null },
  instructor: { currency: "ILS" },
  payment: payments,
});

describe("getFinances", () => {
  it("one row per course, unpriced ones included, and logs every bride once", async () => {
    fake.respond("course", {
      data: [
        course(COURSE, BRIDE, "300.00", [payment(PAYMENT, "100.10", "bride"), payment(PAYMENT2, "0.20", "religious_council")]),
        course(COURSE2, BRIDE2, null, []),
        course(PAYMENT, BRIDE, "50.00", []),
      ],
    });
    const f = await getFinances();
    expect(f?.outstanding).toEqual({ amount: "249.70", currency: "ILS" });
    expect(f?.courses.map((c) => c.debt.state)).toEqual(["open", "no_agreed_price", "open"]);
    expect(f?.courses[0]).not.toHaveProperty("payments");

    const q = fake.dataQueries[0]!;
    expect(hasOp(q, "eq", "tenant_id", TENANT)).toBe(true);
    expect(hasOp(q, "eq", "payment.tenant_id", TENANT)).toBe(true);
    expect(hasOp(q, "is", "payment.deleted_at", null)).toBe(true);
    expect(hasOp(q, "in", "status", ["active", "completed"])).toBe(true);
    expect(fake.accessLogRows.map((r) => [r.bride_id, r.action, r.resource])).toEqual([
      [BRIDE, "read", "payment"],
      [BRIDE2, "read", "payment"],
    ]);
  });

  it("null and unlogged when there is nothing to disclose", async () => {
    fake.respond("course", { data: [] });
    await expect(getFinances()).resolves.toBeNull();
    expect(fake.accessLogRows).toHaveLength(0);
  });

  it("refuses money that arrived as a JSON number", async () => {
    fake.respond("course", { data: [course(COURSE, BRIDE, 300.1, [])] });
    await expect(getFinances()).rejects.toThrow("payment.finances failed (shape).");
    fake.respond("course", { data: [course(COURSE, BRIDE, "300.10", [payment(PAYMENT, 100.1, "bride")])] });
    await expect(getFinances()).rejects.toThrow("payment.finances failed (shape).");
  });
});

describe("getCoursePayments", () => {
  it("every payment with its own payer, newest first, and logs the bride", async () => {
    fake.respond("course", {
      data: course(COURSE, BRIDE, "300.00", [
        payment(PAYMENT, "100", "bride", "2020-01-01"),
        payment(PAYMENT2, "200", "religious_council", "2020-02-01"),
      ]),
    });
    const c = await getCoursePayments(COURSE);
    expect(c?.debt.state).toBe("settled");
    expect(c?.payments.map((p) => [p.id, p.payer, p.standing])).toEqual([
      [PAYMENT2, "religious_council", "paid"],
      [PAYMENT, "bride", "paid"],
    ]);
    expect(hasOp(fake.dataQueries[0]!, "eq", "tenant_id", TENANT)).toBe(true);
    expect(fake.accessLogRows).toEqual([expect.objectContaining({ bride_id: BRIDE, action: "read", resource: "payment" })]);
  });

  it("null for a course that is not hers, or not an id", async () => {
    fake.respond("course", { data: null });
    await expect(getCoursePayments(COURSE)).resolves.toBeNull();
    await expect(getCoursePayments("nope")).resolves.toBeNull();
    expect(fake.accessLogRows).toHaveLength(0);
  });
});
