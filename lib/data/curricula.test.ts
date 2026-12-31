import { beforeEach, describe, expect, it, vi } from "vitest";

import {
  addTopic,
  archiveCurriculum,
  createCurriculum,
  duplicateCurriculum,
  getCurriculum,
  listCurricula,
  reorderTopics,
  updateTopic,
} from "./curricula";
import { FakeClient } from "./testing/fake-client";

const state = vi.hoisted(() => ({ client: undefined as unknown }));
vi.mock("@/lib/supabase/user", () => ({ createUserClient: async () => state.client }));

let fake: FakeClient;
beforeEach(() => {
  fake = new FakeClient();
  state.client = fake;
});

const CUR = "c1000000-0000-4000-8000-000000000001";
const T1 = "71000000-0000-4000-8000-000000000001";
const T2 = "71000000-0000-4000-8000-000000000002";
const NEW = "c1000000-0000-4000-8000-0000000000ff";

const fields = {
  id: CUR,
  name: "מסלול",
  description: null,
  default_session_count: 8,
  default_price: "1200.50",
  is_archived: true,
};
const parsed = {
  id: CUR,
  name: "מסלול",
  description: null,
  defaultSessionCount: 8,
  defaultPrice: "1200.50",
  isArchived: true,
};

describe("reads", () => {
  it("lists, excluding archived unless asked", async () => {
    fake.respondRpc("list_curricula", { data: [{ ...fields, topic_count: 3 }] }).respondRpc("list_curricula", { data: [] });
    await expect(listCurricula({ includeArchived: true })).resolves.toEqual([{ ...parsed, topicCount: 3 }]);
    await expect(listCurricula()).resolves.toEqual([]);
    expect(fake.rpcs.map((r) => r.args)).toEqual([{ p_include_archived: true }, { p_include_archived: false }]);
  });

  it("returns one curriculum with its topics, archived or not", async () => {
    fake.respondRpc("get_curriculum", {
      data: { ...fields, topics: [{ id: T1, order_index: 1, title: "א", description: "ת", estimated_minutes: null }] },
    });
    await expect(getCurriculum(CUR)).resolves.toEqual({
      ...parsed,
      topics: [{ id: T1, orderIndex: 1, title: "א", description: "ת", estimatedMinutes: null }],
    });
  });

  it("null for an unknown id, without a call for a malformed one", async () => {
    await expect(getCurriculum(CUR)).resolves.toBeNull();
    await expect(getCurriculum("nope")).resolves.toBeNull();
    expect(fake.rpcs).toHaveLength(1);
  });
});

describe("writes", () => {
  it("each is exactly one RPC, with parsed values and no table access", async () => {
    for (const name of ["create_curriculum", "duplicate_curriculum", "archive_curriculum", "add_curriculum_topic",
      "update_curriculum_topic", "reorder_curriculum_topics"]) {
      fake.respondRpc(name, { data: NEW });
    }
    const done = { ok: true, value: { id: NEW } };
    await expect(createCurriculum({ name: " מסלול ", defaultPrice: "99.90" })).resolves.toEqual(done);
    await expect(duplicateCurriculum({ curriculumId: CUR, name: "עותק" })).resolves.toEqual(done);
    await expect(archiveCurriculum(CUR)).resolves.toEqual(done);
    await expect(addTopic({ curriculumId: CUR, title: " נושא " })).resolves.toEqual(done);
    await expect(updateTopic({ topicId: T1, title: "x", description: "  ", estimatedMinutes: 45 })).resolves.toEqual(done);
    await expect(reorderTopics({ curriculumId: CUR, topicIds: [T2, T1] })).resolves.toEqual(done);

    expect(fake.rpcs).toEqual([
      { name: "create_curriculum", args: { p_name: "מסלול", p_description: null, p_default_session_count: 8, p_default_price: "99.90" } },
      { name: "duplicate_curriculum", args: { p_curriculum_id: CUR, p_name: "עותק" } },
      { name: "archive_curriculum", args: { p_curriculum_id: CUR } },
      { name: "add_curriculum_topic", args: { p_curriculum_id: CUR, p_title: "נושא", p_description: null, p_estimated_minutes: null } },
      { name: "update_curriculum_topic", args: { p_topic_id: T1, p_title: "x", p_description: null, p_estimated_minutes: 45 } },
      { name: "reorder_curriculum_topics", args: { p_curriculum_id: CUR, p_topic_ids: [T2, T1] } },
    ]);
    expect(fake.queries).toHaveLength(0);
  });

  it("names the invalid fields and calls nothing", async () => {
    await expect(
      createCurriculum({ name: " ", description: "x".repeat(4001), defaultSessionCount: 41, defaultPrice: "1.234" }),
    ).resolves.toEqual({ ok: false, invalid: ["name", "description", "defaultSessionCount", "defaultPrice"] });
    await expect(duplicateCurriculum({ curriculumId: CUR, name: "" })).resolves.toEqual({ ok: false, invalid: ["name"] });
    await expect(addTopic({ curriculumId: CUR, title: "", estimatedMinutes: 0 })).resolves.toEqual({
      ok: false,
      invalid: ["title", "estimatedMinutes"],
    });
    expect(fake.rpcs).toHaveLength(0);
  });

  it("an edit that omits a field is invalid, not a silent clear", async () => {
    await expect(updateTopic({ topicId: T1, title: "x" } as never)).resolves.toEqual({
      ok: false,
      invalid: ["description", "estimatedMinutes"],
    });
    expect(fake.rpcs).toHaveLength(0);
  });

  it.each([undefined, null, 7, "x", {}, []])("hostile input %j is refused, not thrown on", async (input) => {
    for (const fn of [createCurriculum, duplicateCurriculum, archiveCurriculum, addTopic, updateTopic, reorderTopics]) {
      await expect((fn as (i: unknown) => Promise<unknown>)(input)).resolves.toMatchObject({ ok: false });
    }
    await expect(reorderTopics({ curriculumId: CUR, topicIds: [T1, input as never] })).resolves.toEqual({ ok: false });
    expect(fake.rpcs).toHaveLength(0);
  });

  it("P0002 is { ok: false } with no reason; anything else throws the SQLSTATE only", async () => {
    fake.respondRpc("reorder_curriculum_topics", { error: { code: "P0002", message: "m" } });
    await expect(reorderTopics({ curriculumId: CUR, topicIds: [T1] })).resolves.toStrictEqual({ ok: false });
    fake.respondRpc("archive_curriculum", { error: { code: "42501", message: "secret" } });
    await expect(archiveCurriculum(CUR)).rejects.toMatchObject({
      name: "DataAccessError",
      message: "rpc.archive_curriculum failed (42501).",
    });
  });

  it("requires a session", async () => {
    fake.claims = null;
    await expect(archiveCurriculum(CUR)).rejects.toMatchObject({ name: "NotAuthenticatedError" });
    await expect(listCurricula()).rejects.toMatchObject({ name: "NotAuthenticatedError" });
    expect(fake.rpcs).toHaveLength(0);
  });
});
