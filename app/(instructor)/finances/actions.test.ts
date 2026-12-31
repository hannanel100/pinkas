import { beforeEach, expect, it, vi } from "vitest";

import { recordPaymentAction } from "./actions";

const mocks = vi.hoisted(() => ({ recordPayment: vi.fn(), revalidatePath: vi.fn() }));
vi.mock("@/lib/data/payments", () => ({ recordPayment: mocks.recordPayment }));
vi.mock("next/cache", () => ({ revalidatePath: mocks.revalidatePath }));

beforeEach(() => vi.resetAllMocks());

function form(entries: Record<string, string | Blob>): FormData {
  const f = new FormData();
  for (const [k, v] of Object.entries(entries)) f.set(k, v);
  return f;
}

it("passes the named fields and nothing else, amount still a string", async () => {
  mocks.recordPayment.mockResolvedValue({ ok: true, value: { id: "x" } });
  const state = await recordPaymentAction(
    { status: "idle" },
    form({ courseId: "c", amount: " 1200.50 ", method: "bit", payer: "bride", paidAt: "2026-05-01", tenantId: "t" }),
  );
  expect(state).toEqual({ status: "saved" });
  expect(mocks.recordPayment).toHaveBeenCalledWith({
    courseId: "c", amount: "1200.50", method: "bit", payer: "bride", paidAt: "2026-05-01", receiptNumber: "",
  });
  expect(mocks.revalidatePath.mock.calls).toEqual([["/finances"], ["/today"], ["/brides/[id]", "page"]]);
});

it("reports invalid fields and revalidates nothing; a file is not text", async () => {
  mocks.recordPayment.mockResolvedValue({ ok: false, invalid: ["amount"] });
  const state = await recordPaymentAction({ status: "idle" }, form({ amount: new Blob(["1"]) }));
  expect(state).toEqual({ status: "invalid", fields: ["amount"] });
  expect(mocks.recordPayment).toHaveBeenCalledWith(expect.objectContaining({ amount: "", courseId: "" }));
  expect(mocks.revalidatePath).not.toHaveBeenCalled();
});
