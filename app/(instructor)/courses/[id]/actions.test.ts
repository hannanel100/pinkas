import { beforeEach, describe, expect, it, vi } from "vitest";

import { FakeClient, TENANT } from "@/lib/data/testing/fake-client";

import { completeCourseAction, reopenCourseAction } from "./actions";

const state = vi.hoisted(() => ({ client: undefined as unknown, revalidatePath: vi.fn() }));
vi.mock("@/lib/supabase/user", () => ({ createUserClient: async () => state.client }));
vi.mock("next/cache", () => ({ revalidatePath: state.revalidatePath }));

const BRIDE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const COURSE = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";

let fake: FakeClient;
beforeEach(() => {
  fake = new FakeClient();
  state.client = fake;
  state.revalidatePath.mockClear();
});

const row = (over: Record<string, unknown>) => ({
  course_id: COURSE, bride_id: BRIDE, outcome: "completed", outstanding_sessions: 0, bride_status: "completed", ...over,
});

describe("completeCourseAction", () => {
  it("asks first, then completes with the number she acknowledged", async () => {
    fake.respondRpc("complete_course", { data: [row({ outcome: "outstanding", outstanding_sessions: 2, bride_status: "active" })] });
    await expect(completeCourseAction(COURSE)).resolves.toStrictEqual({ ok: false, outstandingSessions: 2 });
    expect(state.revalidatePath).not.toHaveBeenCalled();

    fake.respondRpc("complete_course", { data: [row({ outstanding_sessions: 2 })] });
    await expect(completeCourseAction(COURSE, 2)).resolves.toMatchObject({ ok: true });
    expect(fake.rpcs.map((r) => r.args.p_acknowledged_outstanding)).toEqual([0, 2]);
    expect(state.revalidatePath).toHaveBeenCalledWith("/", "layout");
    expect(fake.accessLogRows.at(-1)).toMatchObject({ tenant_id: TENANT, bride_id: BRIDE, resource: "course", action: "update" });
  });

  it("refuses a forged acknowledgement without reaching the database", async () => {
    await expect(completeCourseAction(COURSE, "99" as never)).resolves.toStrictEqual({ ok: false });
    await expect(completeCourseAction({ id: COURSE } as never)).resolves.toStrictEqual({ ok: false });
    expect(fake.rpcs).toHaveLength(0);
  });

  it("throws when nobody is signed in", async () => {
    fake.claims = null;
    await expect(completeCourseAction(COURSE)).rejects.toThrow("Not authenticated.");
    expect(fake.rpcs).toHaveLength(0);
  });
});

describe("reopenCourseAction", () => {
  it("returns only whether it worked, and refreshes only when it did", async () => {
    fake.respondRpc("reopen_course", { error: { code: "P0002" } });
    await expect(reopenCourseAction(COURSE)).resolves.toStrictEqual({ ok: false });
    expect(state.revalidatePath).not.toHaveBeenCalled();

    fake.respondRpc("reopen_course", { data: [row({ bride_status: "active" })] });
    await expect(reopenCourseAction(COURSE)).resolves.toStrictEqual({ ok: true });
    expect(state.revalidatePath).toHaveBeenCalledOnce();
  });
});
