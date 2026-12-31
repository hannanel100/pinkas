import "server-only";

import {
  defineMutation,
  defineRead,
  notOk,
  ok,
  type FormResult,
  type NoSubjectContext,
  type NoSubjectRpcs,
  type Result,
} from "./context";
import { fail } from "./internal/errors";
import { parseUuid, type Uuid } from "./internal/ids";
import {
  asRow,
  asRows,
  boolField,
  intField,
  optionalDecimalField,
  optionalStringField,
  parseDecimal,
  stringField,
  uuidField,
  type Row,
} from "./internal/values";

/**
 * Curriculum templates — stories A2 and A3. SDD §3.3; migration 0008.
 *
 * A curriculum is a template and names no bride, so every function here is
 * `subjects: "none"` and writes no `access_log` row: the log records access to
 * brides. That also means no database client — each function is one call to one
 * RPC on the `NO_SUBJECT_RPCS` allowlist, which runs under RLS and touches
 * `curriculum` and `curriculum_topic` only.
 *
 * Nothing here reaches a course. A course froze its curriculum when it was
 * created (invariant 6, `courses.createCourse`), so editing, reordering or
 * archiving a template changes no course already taught from it. `duplicate`
 * is a different thing: one template copied to another, sharing nothing.
 *
 * `{ ok: false }` covers "no such id", "another tenant's" and, for a reorder,
 * "your list is out of date" alike; the caller reloads.
 */

export type CurriculumSummary = {
  readonly id: Uuid;
  readonly name: string;
  readonly description: string | null;
  readonly defaultSessionCount: number;
  /** Decimal string; the currency is the instructor's, chosen at the course. */
  readonly defaultPrice: string | null;
  readonly isArchived: boolean;
  readonly topicCount: number;
};

export type CurriculumTopic = {
  readonly id: Uuid;
  readonly orderIndex: number;
  readonly title: string;
  readonly description: string | null;
  readonly estimatedMinutes: number | null;
};

export type Curriculum = Omit<CurriculumSummary, "topicCount"> & {
  readonly topics: readonly CurriculumTopic[];
};

const MAX_NAME = 200;
const MAX_DESCRIPTION = 4000;
const MAX_MINUTES = 1440;
const MAX_SESSIONS = 40; // curriculum.default_session_count CHECK

/* ── Input parsing ───────────────────────────────────────────────────────── */
//
// Server Actions are public endpoints, so these take `unknown`: the declared
// input types are what the screen sends, not what can arrive.

/** Trimmed and non-empty, or `null`. */
function parseName(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const name = value.trim();
  return name === "" || name.length > MAX_NAME ? null : name;
}

/** `undefined` means invalid; blank text is stored as `null`. */
function parseDescription(value: unknown): string | null | undefined {
  if (value === null) return null;
  if (typeof value !== "string" || value.length > MAX_DESCRIPTION) return undefined;
  return value.trim() || null;
}

function isIntBetween(value: unknown, min: number, max: number): value is number {
  return Number.isInteger(value) && (value as number) >= min && (value as number) <= max;
}

/* ── Calling the RPCs ────────────────────────────────────────────────────── */

/** Runs a write RPC. Each returns the uuid it wrote; P0002 is "not hers". */
async function write<K extends keyof NoSubjectRpcs>(
  ctx: NoSubjectContext,
  name: K,
  args: NoSubjectRpcs[K],
): Promise<Result<{ id: Uuid }>> {
  const { data, error } = await ctx.rpc(name, args);
  if (error) {
    if (error.code === "P0002") return notOk;
    fail(`rpc.${name}`, error);
  }
  const id = parseUuid(data);
  if (!id) fail(`rpc.${name}`, { code: "shape" });
  return ok({ id });
}

function parseCurriculumFields(op: string, row: Row): Omit<CurriculumSummary, "topicCount"> {
  return {
    id: uuidField(op, row, "id"),
    name: stringField(op, row, "name"),
    description: optionalStringField(op, row, "description"),
    defaultSessionCount: intField(op, row, "default_session_count"),
    defaultPrice: optionalDecimalField(op, row, "default_price"),
    isArchived: boolField(op, row, "is_archived"),
  };
}

/* ── Reads ───────────────────────────────────────────────────────────────── */

const LIST = "rpc.list_curricula";

/** Her curricula, oldest first; archived ones last, and only when asked for. */
export const listCurricula = defineRead(
  { resource: "curriculum", subjects: "none" },
  async (
    ctx,
    options?: { readonly includeArchived?: boolean },
  ): Promise<readonly CurriculumSummary[]> => {
    const { data, error } = await ctx.rpc("list_curricula", {
      p_include_archived: options?.includeArchived === true,
    });
    if (error) fail(LIST, error);
    return asRows(LIST, data).map((row) => ({
      ...parseCurriculumFields(LIST, row),
      topicCount: intField(LIST, row, "topic_count"),
    }));
  },
);

const GET = "rpc.get_curriculum";

/**
 * One curriculum with its topics in order, or `null`. An archived one is
 * returned like any other: courses created from it still name it.
 */
export const getCurriculum = defineRead(
  { resource: "curriculum", subjects: "none" },
  async (ctx, curriculumId: string): Promise<Curriculum | null> => {
    const id = parseUuid(curriculumId);
    if (!id) return null;
    const { data, error } = await ctx.rpc("get_curriculum", { p_curriculum_id: id });
    if (error) fail(GET, error);
    if (data === null) return null;
    const row = asRow(GET, data);
    return {
      ...parseCurriculumFields(GET, row),
      topics: asRows(GET, row.topics).map((t) => ({
        id: uuidField(GET, t, "id"),
        orderIndex: intField(GET, t, "order_index"),
        title: stringField(GET, t, "title"),
        description: optionalStringField(GET, t, "description"),
        estimatedMinutes:
          t.estimated_minutes === null ? null : intField(GET, t, "estimated_minutes"),
      })),
    };
  },
);

/* ── Curricula ───────────────────────────────────────────────────────────── */

/** No `id`: the database generates it (security review of #55). */
export type NewCurriculum = {
  readonly name: string;
  readonly description?: string | null;
  /** 1–40; defaults to 8. */
  readonly defaultSessionCount?: number;
  /** Decimal string (A4). */
  readonly defaultPrice?: string | null;
  readonly id?: never;
  readonly tenantId?: never;
};
export type NewCurriculumField = "name" | "description" | "defaultSessionCount" | "defaultPrice";

/** Creates an empty curriculum. Topics are added one at a time (A2). */
export const createCurriculum = defineMutation(
  { resource: "curriculum", action: "create", subjects: "none" },
  async (ctx, input: NewCurriculum): Promise<FormResult<{ id: Uuid }, NewCurriculumField>> => {
    const invalid: NewCurriculumField[] = [];
    const name = parseName(input?.name);
    if (!name) invalid.push("name");
    const description = parseDescription(input?.description ?? null);
    if (description === undefined) invalid.push("description");
    const sessions = input?.defaultSessionCount ?? 8;
    if (!isIntBetween(sessions, 1, MAX_SESSIONS)) invalid.push("defaultSessionCount");
    const rawPrice = input?.defaultPrice ?? null;
    const price = rawPrice === null ? null : parseDecimal(rawPrice);
    if (rawPrice !== null && price === null) invalid.push("defaultPrice");
    if (invalid.length > 0 || !name || description === undefined) return { ok: false, invalid };

    return write(ctx, "create_curriculum", {
      p_name: name,
      p_description: description,
      p_default_session_count: sessions,
      p_default_price: price,
    });
  },
);

/**
 * Copies a curriculum and its topics to new rows (A3). The copy shares nothing
 * with the original. `name` comes from the caller because a default such as
 * "copy of …" is product copy, which lives in the translation layer.
 */
export const duplicateCurriculum = defineMutation(
  { resource: "curriculum", action: "create", subjects: "none" },
  async (
    ctx,
    input: { readonly curriculumId: string; readonly name: string },
  ): Promise<FormResult<{ id: Uuid }, "name">> => {
    const id = parseUuid(input?.curriculumId);
    if (!id) return notOk;
    const name = parseName(input.name);
    if (!name) return { ok: false, invalid: ["name"] };
    return write(ctx, "duplicate_curriculum", { p_curriculum_id: id, p_name: name });
  },
);

/** Hides a curriculum from the default list. Never deletes it; repeatable. */
export const archiveCurriculum = defineMutation(
  { resource: "curriculum", action: "update", subjects: "none" },
  async (ctx, curriculumId: string): Promise<Result<{ id: Uuid }>> => {
    const id = parseUuid(curriculumId);
    if (!id) return notOk;
    return write(ctx, "archive_curriculum", { p_curriculum_id: id });
  },
);

/* ── Topics ──────────────────────────────────────────────────────────────── */

export type TopicField = "title" | "description" | "estimatedMinutes";

type TopicValues = {
  readonly p_title: string;
  readonly p_description: string | null;
  readonly p_estimated_minutes: number | null;
};

function parseTopic(
  title: unknown,
  description: unknown,
  minutes: unknown,
): { readonly values: TopicValues } | { readonly invalid: readonly TopicField[] } {
  const invalid: TopicField[] = [];
  const p_title = parseName(title);
  if (!p_title) invalid.push("title");
  const p_description = parseDescription(description);
  if (p_description === undefined) invalid.push("description");
  if (minutes !== null && !isIntBetween(minutes, 1, MAX_MINUTES)) invalid.push("estimatedMinutes");
  if (invalid.length > 0 || !p_title || p_description === undefined) return { invalid };
  return { values: { p_title, p_description, p_estimated_minutes: minutes as number | null } };
}

/** Only the title is required — the one-tap path of A2. */
export type NewTopic = {
  readonly curriculumId: string;
  readonly title: string;
  readonly description?: string | null;
  readonly estimatedMinutes?: number | null;
  readonly id?: never;
  readonly tenantId?: never;
};

/** Appends a topic at the end of the curriculum. */
export const addTopic = defineMutation(
  { resource: "curriculum", action: "create", subjects: "none" },
  async (ctx, input: NewTopic): Promise<FormResult<{ id: Uuid }, TopicField>> => {
    const curriculumId = parseUuid(input?.curriculumId);
    if (!curriculumId) return notOk;
    const topic = parseTopic(
      input.title,
      input.description ?? null,
      input.estimatedMinutes ?? null,
    );
    if ("invalid" in topic) return { ok: false, invalid: topic.invalid };
    return write(ctx, "add_curriculum_topic", { p_curriculum_id: curriculumId, ...topic.values });
  },
);

/**
 * All three values, always: this replaces them. An omitted field is invalid
 * rather than "leave it alone", so a caller that forgets one cannot silently
 * clear it.
 */
export type TopicEdit = {
  readonly topicId: string;
  readonly title: string;
  readonly description: string | null;
  readonly estimatedMinutes: number | null;
};

/** Edits a topic in place. Its position is `reorderTopics`' business. */
export const updateTopic = defineMutation(
  { resource: "curriculum", action: "update", subjects: "none" },
  async (ctx, input: TopicEdit): Promise<FormResult<{ id: Uuid }, TopicField>> => {
    const topicId = parseUuid(input?.topicId);
    if (!topicId) return notOk;
    const topic = parseTopic(input.title, input.description, input.estimatedMinutes);
    if ("invalid" in topic) return { ok: false, invalid: topic.invalid };
    return write(ctx, "update_curriculum_topic", { p_topic_id: topicId, ...topic.values });
  },
);

/**
 * Writes the whole order at once: `topicIds` is every topic of the
 * curriculum, first to last. The database assigns the positions in a single
 * UPDATE against the deferred constraint (SDD §3.3). A list that is not
 * exactly the current topics — one was added in another tab — is refused.
 */
export const reorderTopics = defineMutation(
  { resource: "curriculum", action: "update", subjects: "none" },
  async (
    ctx,
    input: { readonly curriculumId: string; readonly topicIds: readonly string[] },
  ): Promise<Result<{ id: Uuid }>> => {
    const curriculumId = parseUuid(input?.curriculumId);
    if (!curriculumId || !Array.isArray(input.topicIds)) return notOk;
    const topicIds = input.topicIds.map(parseUuid);
    if (topicIds.includes(null)) return notOk;
    return write(ctx, "reorder_curriculum_topics", {
      p_curriculum_id: curriculumId,
      p_topic_ids: topicIds as Uuid[],
    });
  },
);
