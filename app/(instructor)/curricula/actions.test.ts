import { beforeEach, describe, expect, it, vi } from "vitest";

import * as actions from "./actions";

const mocks = vi.hoisted(() => ({
  revalidatePath: vi.fn(),
  data: {
    createCurriculum: vi.fn(),
    duplicateCurriculum: vi.fn(),
    archiveCurriculum: vi.fn(),
    addTopic: vi.fn(),
    updateTopic: vi.fn(),
    reorderTopics: vi.fn(),
  },
}));
vi.mock("next/cache", () => ({ revalidatePath: mocks.revalidatePath }));
vi.mock("@/lib/data/curricula", () => mocks.data);

beforeEach(() => vi.clearAllMocks());

const names = Object.keys(mocks.data) as (keyof typeof mocks.data)[];

describe("curricula Server Actions", () => {
  it("there is one per write and no other export", () => {
    expect(Object.keys(actions).sort()).toEqual(names.map((n) => `${n}Action`).sort());
  });

  it.each(names)("%sAction passes its input on and refreshes only after a write", async (name) => {
    const action = actions[`${name}Action`] as (input: unknown) => Promise<unknown>;
    const input = { any: "input" };

    mocks.data[name].mockResolvedValueOnce({ ok: false });
    await expect(action(input)).resolves.toEqual({ ok: false });
    expect(mocks.revalidatePath).not.toHaveBeenCalled();

    const done = { ok: true, value: { id: "x" } };
    mocks.data[name].mockResolvedValueOnce(done);
    await expect(action(input)).resolves.toBe(done);
    expect(mocks.revalidatePath).toHaveBeenCalledExactlyOnceWith("/curricula");
    expect(mocks.data[name]).toHaveBeenLastCalledWith(input);
  });
});
