import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import {
  completeCourse,
  confirmSchedule,
  createCourse,
  recomputeSchedule,
  reopenCourse,
  type NewCourse,
} from "./courses";
import { FakeClient, TENANT, hasOp, opsOf } from "./testing/fake-client";

const state = vi.hoisted(() => ({ client: undefined as unknown }));
vi.mock("@/lib/supabase/user", () => ({ createUserClient: async () => state.client }));

const BRIDE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const CUR = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
const COURSE = "cccccccc-cccc-4ccc-8ccc-cccccccccccc";
const T1 = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee1";
const T2 = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee2";
const S1 = "dddddddd-dddd-4ddd-8ddd-ddddddddddd1";
const S2 = "dddddddd-dddd-4ddd-8ddd-ddddddddddd2";
const OTHER = "ffffffff-ffff-4fff-8fff-ffffffffffff";

let fake: FakeClient;
beforeEach(() => {
  fake = new FakeClient();
  state.client = fake;
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-04T09:00:00Z"));
});
afterEach(() => vi.useRealTimers());

const curriculumRow = {
  id: CUR, name: "מסלול בסיסי", description: null, default_session_count: 4, default_price: "2400.00",
  curriculum_topic: [
    { id: T2, order_index: 2, title: "ב", description: null, estimated_minutes: 60, deleted_at: null },
    { id: T1, order_index: 1, title: "א", description: null, estimated_minutes: null, deleted_at: null },
    { id: OTHER, order_index: 3, title: "deleted", description: null, estimated_minutes: null, deleted_at: "2026-01-01" },
  ],
};

const snapshot = {
  curriculum: { id: CUR, name: "מסלול בסיסי", description: null, defaultSessionCount: 4 },
  topics: [
    { id: T1, orderIndex: 1, title: "א", description: null, estimatedMinutes: null },
    { id: T2, orderIndex: 2, title: "ב", description: null, estimatedMinutes: 60 },
  ],
};

describe("createCourse", () => {
  it("freezes the curriculum into a snapshot, derives the deadline, and logs the bride", async () => {
    fake.respond("curriculum", { data: curriculumRow });
    fake.respond("bride", {
      data: { id: BRIDE, wedding_date: "2027-03-01", instructor: { default_buffer_days: 14, default_price: null } },
    });
    fake.respond("course", { data: { id: COURSE } });

    await expect(createCourse({ brideId: BRIDE, curriculumId: CUR })).resolves.toEqual({
      ok: true,
      value: { id: COURSE },
    });
    const [cur, bride, ins] = fake.dataQueries;
    expect(hasOp(cur!, "eq", "tenant_id", TENANT)).toBe(true);
    expect(hasOp(bride!, "eq", "tenant_id", TENANT)).toBe(true);
    const row = opsOf(ins!, "insert")[0]![0] as Record<string, unknown>;
    expect(row).not.toHaveProperty("id");
    expect(row).toMatchObject({
      tenant_id: TENANT, bride_id: BRIDE, curriculum_id: CUR, snapshot_version: 1,
      target_end_date: "2027-02-15", buffer_days: 14, agreed_price: "2400.00", status: "draft",
    });
    expect(row.curriculum_snapshot).toEqual(snapshot);
    expect(fake.accessLogRows).toEqual([expect.objectContaining({ bride_id: BRIDE, resource: "course", action: "create" })]);
  });

  it("never forwards a client-supplied id", async () => {
    // @ts-expect-error — NewCourse has no id.
    const typed: NewCourse = { brideId: BRIDE, curriculumId: CUR, id: OTHER };
    void typed;
    fake.respond("curriculum", { data: curriculumRow });
    fake.respond("bride", { data: { id: BRIDE, wedding_date: null, instructor: { default_buffer_days: 14, default_price: null } } });
    fake.respond("course", { data: { id: COURSE } });
    await createCourse({ brideId: BRIDE, curriculumId: CUR, id: OTHER } as unknown as NewCourse);
    const row = opsOf(fake.dataQueries[2]!, "insert")[0]![0] as Record<string, unknown>;
    expect(row).not.toHaveProperty("id");
    expect(row.target_end_date).toBeNull();
  });

  it("refuses a float price and another tenant's curriculum", async () => {
    await expect(createCourse({ brideId: BRIDE, curriculumId: CUR, agreedPrice: "24.999" })).resolves.toEqual({
      ok: false,
      invalid: ["agreedPrice"],
    });
    fake.respond("curriculum", { data: null });
    fake.respond("bride", { data: null });
    await expect(createCourse({ brideId: BRIDE, curriculumId: OTHER })).resolves.toEqual({
      ok: false,
      invalid: ["curriculumId"],
    });
    expect(fake.accessLogRows).toHaveLength(0);
  });
});

const courseRow = (sessions: unknown[], status = "active") => ({
  id: COURSE, status, start_date: null, buffer_days: 14, snapshot_version: 1, curriculum_snapshot: snapshot,
  bride: { id: BRIDE, wedding_date: "2027-03-01", deleted_at: null },
  session: sessions,
});

const sess = (over: Record<string, unknown>) => ({
  id: S1, order_index: 1, scheduled_at: null, status: "planned", is_pinned: false,
  deleted_at: null, ...over,
});

describe("recomputeSchedule", () => {
  it("returns a proposal and writes nothing (§7.5)", async () => {
    fake.respond("course", {
      data: courseRow([sess({ id: S1, order_index: 1, status: "done", scheduled_at: "2026-09-20T15:00:00Z" })]),
    });
    fake.respond("blackout_date", { data: [] });
    const result = await recomputeSchedule(COURSE, { cadence: { kind: "perWeek", n: 1 } });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    const slots = result.value.proposal.slots;
    expect(slots).toHaveLength(4);
    expect(slots.find((s) => s.orderIndex === 1)).toMatchObject({ source: "completed", date: "2026-09-20" });
    for (const q of fake.dataQueries) {
      for (const m of ["insert", "update", "upsert", "delete"]) expect(opsOf(q, m)).toHaveLength(0);
    }
    expect(fake.accessLogRows).toEqual([expect.objectContaining({ bride_id: BRIDE, resource: "schedule", action: "read" })]);
  });

  it("refuses a bad cadence and a course that is not hers", async () => {
    await expect(recomputeSchedule(COURSE, { cadence: { kind: "perWeek", n: 0 } })).resolves.toStrictEqual({ ok: false });
    fake.respond("course", { data: null });
    await expect(recomputeSchedule(COURSE, { cadence: { kind: "perWeek", n: 1 } })).resolves.toStrictEqual({ ok: false });
    expect(fake.accessLogRows).toHaveLength(0);
  });
});

const confirmation = (over: Record<string, unknown> = {}) => ({
  course_id: COURSE, bride_id: BRIDE, bride_status: "active", session_ids: [S2, S1], ...over,
});
const slot = (orderIndex: number, date: string) => ({ orderIndex, date: date as never });

describe("confirmSchedule", () => {
  it("is one RPC that sends no session id, and logs the bride", async () => {
    fake.respondRpc("confirm_schedule", { data: [confirmation()] });
    await expect(
      confirmSchedule({ courseId: COURSE, time: "18:00", slots: [slot(4, "2026-10-31"), slot(2, "2026-10-17")] }),
    ).resolves.toEqual({ ok: true, value: { sessionIds: [S2, S1], brideStatus: "active" } });
    expect(fake.dataQueries).toHaveLength(0);
    expect(fake.rpcs).toEqual([
      {
        name: "confirm_schedule",
        args: {
          p_course_id: COURSE,
          p_order_indices: [4, 2],
          p_scheduled_at: ["2026-10-31 18:00:00 Asia/Jerusalem", "2026-10-17 18:00:00 Asia/Jerusalem"],
          p_set_location: false,
          p_location: null,
          p_duration_minutes: null,
        },
      },
    ]);
    expect(fake.accessLogRows).toEqual([
      expect.objectContaining({ tenant_id: TENANT, bride_id: BRIDE, resource: "schedule", action: "update" }),
    ]);
  });

  it("tells a location left alone from one that is cleared", async () => {
    for (const [location, set, sent] of [["  בית ", true, "בית"], [null, true, null], ["  ", true, null], [undefined, false, null]] as const) {
      fake.respondRpc("confirm_schedule", { data: [confirmation()] });
      await confirmSchedule({ courseId: COURSE, time: "18:00", slots: [], location, durationMinutes: 90 });
      expect(fake.rpcs.at(-1)!.args).toMatchObject({ p_set_location: set, p_location: sent, p_duration_minutes: 90 });
    }
  });

  it("reports a cancelled bride: confirmed, and still cancelled", async () => {
    fake.respondRpc("confirm_schedule", { data: [confirmation({ bride_status: "cancelled" })] });
    await expect(confirmSchedule({ courseId: COURSE, time: "18:00", slots: [] })).resolves.toMatchObject({
      ok: true,
      value: { brideStatus: "cancelled" },
    });
  });

  it("is a bare { ok: false } for a course that is not hers or not open, and for bad input", async () => {
    fake.respondRpc("confirm_schedule", { error: { code: "P0002" } });
    await expect(confirmSchedule({ courseId: COURSE, time: "18:00", slots: [] })).resolves.toStrictEqual({ ok: false });
    for (const bad of [
      { courseId: "nope" }, { time: "6pm" }, { durationMinutes: 0 },
      { slots: [slot(1, "2026-10-10"), slot(1, "2026-10-11")] }, { slots: [slot(0, "2026-10-10")] }, { slots: [slot(1, "2026-02-30")] },
    ]) {
      await expect(confirmSchedule({ courseId: COURSE, time: "18:00", slots: [], ...bad })).resolves.toStrictEqual({ ok: false });
    }
    expect(fake.rpcs).toHaveLength(1);
    expect(fake.accessLogRows).toHaveLength(0);
  });

  it("throws on any other database error", async () => {
    fake.respondRpc("confirm_schedule", { error: { code: "22023" } });
    await expect(confirmSchedule({ courseId: COURSE, time: "18:00", slots: [] })).rejects.toThrow("rpc.confirm_schedule failed (22023).");
  });
});

const completion = (over: Record<string, unknown> = {}) => ({
  course_id: COURSE, bride_id: BRIDE, outcome: "completed", outstanding_sessions: 0, bride_status: "completed", ...over,
});

describe("completeCourse", () => {
  it("is one RPC, acknowledges nothing by default, and logs the bride", async () => {
    fake.respondRpc("complete_course", { data: [completion()] });
    await expect(completeCourse(COURSE)).resolves.toEqual({
      ok: true,
      value: { courseId: COURSE, brideArchived: true, outstandingSessions: 0 },
    });
    expect(fake.dataQueries).toHaveLength(0);
    expect(fake.rpcs).toEqual([
      { name: "complete_course", args: { p_course_id: COURSE, p_acknowledged_outstanding: 0 } },
    ]);
    expect(fake.accessLogRows).toEqual([
      expect.objectContaining({ tenant_id: TENANT, bride_id: BRIDE, resource: "course", action: "update" }),
    ]);
  });

  it("refuses with the outstanding count, and logs that it was disclosed", async () => {
    fake.respondRpc("complete_course", {
      data: [completion({ outcome: "outstanding", outstanding_sessions: 3, bride_status: "active" })],
    });
    await expect(completeCourse(COURSE)).resolves.toStrictEqual({ ok: false, outstandingSessions: 3 });
    expect(fake.accessLogRows).toEqual([expect.objectContaining({ bride_id: BRIDE })]);
  });

  it("passes the acknowledged count, and says when she is still being taught", async () => {
    fake.respondRpc("complete_course", { data: [completion({ outstanding_sessions: 3, bride_status: "active" })] });
    await expect(completeCourse(COURSE, { acknowledgedOutstanding: 3 })).resolves.toEqual({
      ok: true,
      value: { courseId: COURSE, brideArchived: false, outstandingSessions: 3 },
    });
    expect(fake.rpcs[0]!.args.p_acknowledged_outstanding).toBe(3);
  });

  it("is a bare { ok: false } for a course that is not hers, and for bad input", async () => {
    fake.respondRpc("complete_course", { error: { code: "P0002" } });
    await expect(completeCourse(COURSE)).resolves.toStrictEqual({ ok: false });
    await expect(completeCourse("nope")).resolves.toStrictEqual({ ok: false });
    for (const n of [-1, 1.5, Number.NaN, "3"]) {
      await expect(completeCourse(COURSE, { acknowledgedOutstanding: n as never })).resolves.toStrictEqual({ ok: false });
    }
    expect(fake.rpcs).toHaveLength(1);
    expect(fake.accessLogRows).toHaveLength(0);
  });

  it("throws on any other database error, and when the log cannot be written", async () => {
    fake.respondRpc("complete_course", { error: { code: "42501" } });
    await expect(completeCourse(COURSE)).rejects.toThrow("rpc.complete_course failed (42501).");
    fake.respondRpc("complete_course", { data: [completion()] });
    fake.respond("access_log", { error: { code: "42501" } });
    await expect(completeCourse(COURSE)).rejects.toThrow("access_log.insert");
  });
});

describe("reopenCourse", () => {
  it("is one RPC and logs the bride", async () => {
    fake.respondRpc("reopen_course", { data: [{ course_id: COURSE, bride_id: BRIDE, bride_status: "active" }] });
    await expect(reopenCourse(COURSE)).resolves.toEqual({ ok: true, value: { courseId: COURSE } });
    expect(fake.rpcs).toEqual([{ name: "reopen_course", args: { p_course_id: COURSE } }]);
    expect(fake.accessLogRows).toEqual([
      expect.objectContaining({ bride_id: BRIDE, resource: "course", action: "update" }),
    ]);
  });

  it("is a bare { ok: false } for a course that is not hers", async () => {
    fake.respondRpc("reopen_course", { error: { code: "P0002" } });
    await expect(reopenCourse(COURSE)).resolves.toStrictEqual({ ok: false });
    expect(fake.accessLogRows).toHaveLength(0);
  });
});
