import { execFileSync } from "node:child_process";
import { randomUUID } from "node:crypto";

import { beforeAll, describe, expect, it, vi } from "vitest";

import { postgrestClient, signJwt } from "@/lib/supabase/testing/postgrest-client";

import { createBride, getBrideCard, listBrides } from "./brides";
import {
  completeCourse,
  confirmSchedule,
  createCourse,
  recomputeSchedule,
  reopenCourse,
} from "./courses";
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
import { bootstrapInstructor } from "./instructor";
import { getCoursePayments, getFinances, recordPayment } from "./payments";
import { readSessionRecords, upsertSessionRecord } from "./records";
import { cancel, markDone, reschedule } from "./sessions";
import { getTodayScreen } from "./today";

/**
 * `lib/data/` against real Postgres + PostgREST, built from
 * `supabase/migrations/` — real RLS, real grants, real RPCs. Opt-in: set
 *
 *   PINKAS_IT_POSTGREST_URL   e.g. http://127.0.0.1:3000
 *   PINKAS_IT_JWT_SECRET      PostgREST's jwt-secret
 *   PINKAS_IT_DATABASE_URL    superuser URL of the same database, for assertions
 *
 * Skipped otherwise. scripts/integration-stack.sh starts both and prints these;
 * `pnpm run test:integration`, which CI runs, fails if anything here is skipped.
 *
 * The superuser connection only READS, to assert what the data layer wrote —
 * above all the access log. Every fixture is created through `lib/data/`.
 */

const URL_ = process.env.PINKAS_IT_POSTGREST_URL;
const SECRET = process.env.PINKAS_IT_JWT_SECRET;
const DB = process.env.PINKAS_IT_DATABASE_URL;

const state = vi.hoisted(() => ({ claims: {} as Record<string, unknown> }));
vi.mock("@/lib/supabase/user", () => ({
  createUserClient: async () => postgrestClient(URL_!, SECRET!, state.claims),
}));

function as(tenant: string) {
  state.claims = { sub: tenant, role: "authenticated" };
}

function sql(query: string): string {
  return execFileSync("psql", [DB!, "-Atq", "-v", "ON_ERROR_STOP=1", "-c", query], {
    encoding: "utf8",
  }).trim();
}

const A = randomUUID();
const B = randomUUID();
// Relative to today: a fixed date passes, and then no slot can be proposed.
const daysFromNow = (n: number) => new Date(Date.now() + n * 86_400_000).toISOString().slice(0, 10);
const WEDDING = daysFromNow(90);
const DEADLINE = daysFromNow(90 - 14);
const REBOOKED = daysFromNow(70);
const NOTE = `secret note ${randomUUID()}`;
const templates = [{ name: "reminder", body: "שלום {{bride_name}}, נתראה ב-{{date}}" }];
const curriculum = {
  name: "מסלול",
  defaultSessionCount: 3,
  topics: [{ title: "א" }, { title: "ב" }, { title: "ג" }],
};

let brideA: string;
let courseA: string;
let sessions: { id: string; order_index: number }[];

describe.skipIf(!URL_ || !SECRET || !DB)("lib/data against Postgres + PostgREST", () => {
  beforeAll(async () => {
    for (const [tenant, phone] of [[A, "050-111-1111"], [B, "050-222-2222"]] as const) {
      as(tenant);
      const r = await bootstrapInstructor({ fullName: "מדריכה", phone, templates, curriculum });
      expect(r).toEqual({ ok: true, value: { instructorId: tenant, wasCreated: true } });
    }
  });

  it("bootstrap is idempotent and seeded the templates", async () => {
    as(A);
    await expect(bootstrapInstructor({ fullName: "מדריכה", phone: "0501111111", templates, curriculum })).resolves.toEqual({
      ok: true,
      value: { instructorId: A, wasCreated: false },
    });
    expect(sql(`select count(*) from message_template where tenant_id = '${A}' and is_system`)).toBe("1");
    expect(sql(`select phone from instructor where id = '${A}'`)).toBe("+972501111111");
  });

  it("creates a bride, a course with a snapshot, and confirms a proposed schedule", async () => {
    as(A);
    const bride = await createBride({ firstName: "נועה", phone: "054-765-4321", weddingDate: WEDDING as never });
    expect(bride.ok).toBe(true);
    brideA = (bride as { value: { id: string } }).value.id;
    expect(sql(`select phone from bride where id = '${brideA}'`)).toBe("+972547654321");

    const curId = sql(`select id from curriculum where tenant_id = '${A}'`);
    const course = await createCourse({ brideId: brideA, curriculumId: curId, agreedPrice: "2400.50" });
    expect(course.ok).toBe(true);
    courseA = (course as { value: { id: string } }).value.id;
    expect(sql(`select target_end_date || ' ' || agreed_price || ' ' || status || ' ' || jsonb_array_length(curriculum_snapshot->'topics') from course where id = '${courseA}'`))
      .toBe(`${DEADLINE} 2400.50 draft 3`);

    const proposal = await recomputeSchedule(courseA, { cadence: { kind: "perWeek", n: 1 } });
    expect(proposal.ok).toBe(true);
    if (!proposal.ok) return;
    expect(sql(`select count(*) from session where course_id = '${courseA}'`)).toBe("0"); // proposes, never writes
    expect(sql(`select status from bride where id = '${brideA}'`)).toBe("lead"); // a draft changes nothing

    const slots = proposal.value.proposal.slots.map((s) => ({ orderIndex: s.orderIndex, date: s.date }));
    const confirmed = await confirmSchedule({ courseId: courseA, slots, time: "18:00", location: "בית" });
    expect(confirmed.ok).toBe(true);
    expect(sql(`select status from course where id = '${courseA}'`)).toBe("active");
    expect(
      sql(`select string_agg(distinct to_char(scheduled_at at time zone 'Asia/Jerusalem', 'HH24:MI'), ',') from session where course_id = '${courseA}'`),
    ).toBe("18:00");
    sessions = JSON.parse(
      sql(`select json_agg(json_build_object('id', id, 'order_index', order_index) order by order_index) from session where course_id = '${courseA}'`),
    );
    expect(sessions).toHaveLength(3);

    // a retry converges instead of duplicating
    await confirmSchedule({ courseId: courseA, slots, time: "18:00" });
    expect(sql(`select count(*) from session where course_id = '${courseA}'`)).toBe("3");
  });

  it("marks done, writes a private record, and reads the card through the audited reader", async () => {
    as(A);
    await expect(markDone(sessions[0]!.id)).resolves.toEqual({ ok: true, value: { sessionId: sessions[0]!.id } });
    const up = await upsertSessionRecord({
      sessionId: sessions[0]!.id,
      coveredTopicIds: [],
      privateNote: NOTE,
      needsReviewNote: "carry forward",
    });
    expect(up.ok).toBe(true);

    const card = await getBrideCard(brideA);
    expect(card?.courses[0]?.sessions[0]?.record?.privateNote).toBe(NOTE);
    expect(card?.courses[0]?.agreedPrice).toEqual({ amount: "2400.50", currency: "ILS" });

    // two resources, one request id — what was disclosed, not which function ran
    const rows = sql(
      `select resource || ':' || actor_kind from access_log where tenant_id = '${A}' and request_id = (
         select request_id from access_log where tenant_id = '${A}' and resource = 'bride_card' order by id desc limit 1)
       order by resource`,
    );
    expect(rows.split("\n")).toEqual(["bride_card:instructor", "session_record:instructor"]);
  });

  it("reschedules a cancelled session into a linked replacement", async () => {
    as(A);
    const s = sessions[1]!.id;
    await expect(cancel(s)).resolves.toMatchObject({ ok: true });
    const r = await reschedule(s, { date: REBOOKED as never, time: "10:15" });
    expect(r.ok).toBe(true);
    expect(sql(`select status from session where id = '${s}'`)).toBe("cancelled");
    expect(
      sql(`select to_char(scheduled_at at time zone 'Asia/Jerusalem', 'YYYY-MM-DD HH24:MI') || ' ' || is_pinned from session where rescheduled_from_session_id = '${s}'`),
    ).toBe(`${REBOOKED} 10:15 true`);
  });

  it("Today is one RPC whose log rows are written in-database", async () => {
    as(A);
    const before = Number(sql(`select count(*) from access_log where tenant_id = '${A}' and resource = 'today_screen'`));
    const screen = await getTodayScreen();
    expect(screen.payments.outstanding.currency).toBe("ILS");
    expect(screen.risk.length + screen.onTrackCount).toBe(1);
    const after = Number(sql(`select count(*) from access_log where tenant_id = '${A}' and resource = 'today_screen'`));
    expect(after - before).toBe(1); // one bride in the document
  });

  it("payments: many payers sum exactly, and the list adds up to Today's number", async () => {
    as(A);
    const day = (offset: number) => sql(`select ((now() at time zone 'Asia/Jerusalem')::date + (${offset}))::text`);
    const [past, today, future] = [day(-10), day(0), day(30)];
    const curId = sql(`select id from curriculum where tenant_id = '${A}'`);
    const course = async (agreedPrice: string | null, status: string) => {
      const c = await createCourse({ brideId: brideA, curriculumId: curId, agreedPrice });
      if (!c.ok) throw new Error("fixture course");
      // Completion is #14's; until it lands no lib/data function reaches these states.
      sql(`update course set status = '${status}' where id = '${c.value.id}'`);
      return c.value.id;
    };
    const pay = (courseId: string, amount: string, payer = "bride", paidAt = past) =>
      recordPayment({ courseId, amount, method: "bit", payer, paidAt });
    const balance = async (id: string) => {
      const c = await getCoursePayments(id);
      return [c?.debt, c?.paid.amount];
    };
    const ils = (amount: string) => ({ amount, currency: "ILS" });

    // courseA: 2400.50 agreed, active. Two payers, float-hostile amounts, dated up to today.
    for (const [amount, payer, on] of [["0.10", "bride", past], ["0.20", "religious_council", past], ["1000", "family", today]] as const) {
      expect((await pay(courseA, amount, payer, on)).ok).toBe(true);
    }
    expect(await balance(courseA)).toEqual([
      { state: "open", agreedPrice: ils("2400.50"), outstanding: ils("1400.20") },
      "1000.30",
    ]);

    const full = await course("300.30", "completed");
    await pay(full, "100.10");
    await pay(full, "200.20", "family");
    expect(await balance(full)).toEqual([{ state: "settled", agreedPrice: ils("300.30") }, "300.30"]);

    const over = await course("99999999.99", "active");
    await pay(over, "99999999.99");
    await pay(over, "0.01", "other");
    expect(await balance(over)).toEqual([
      { state: "overpaid", agreedPrice: ils("99999999.99"), overpaidBy: ils("0.01") },
      "100000000.00",
    ]);

    const unpriced = await course(null, "active");
    await pay(unpriced, "50");
    expect(await balance(unpriced)).toEqual([{ state: "no_agreed_price" }, "50.00"]);

    const cheque = await course("500", "active");
    await pay(cheque, "500", "bride", future);
    const c = await getCoursePayments(cheque);
    expect(c).toMatchObject({ debt: { state: "open", outstanding: ils("500.00") }, postDated: ils("500.00") });
    expect(c?.payments[0]?.standing).toBe("post_dated");

    // A foreign-currency payment (nothing in lib/data writes one) and a deleted one.
    sql(`insert into payment (tenant_id, course_id, amount, currency, method, paid_at, deleted_at) values
      ('${A}', '${cheque}', 70, 'USD', 'cash', '${past}', null), ('${A}', '${cheque}', 80, 'ILS', 'cash', '${past}', now())`);

    const cancelled = await course("5000", "cancelled");
    expect(await balance(cancelled)).toEqual([{ state: "not_due", agreedPrice: ils("5000.00") }, "0.00"]);

    const finances = await getFinances();
    const screen = await getTodayScreen();
    expect(finances?.outstanding).toEqual(ils("1900.20"));
    expect(screen.payments.outstanding).toEqual(finances?.outstanding);
    expect(screen.payments.openCourseCount).toBe(finances?.courses.filter((x) => x.debt.state === "open").length);
    expect(screen.payments.otherCurrencyPaymentCount).toBe(1);
    expect(finances?.courses.map((x) => x.otherCurrencyPaymentCount).reduce((a, b) => a + b, 0)).toBe(1);
    expect(finances?.courses.map((x) => x.courseId).sort()).toEqual([courseA, full, over, unpriced, cheque].sort());

    const logged = (action: string) =>
      sql(`select count(*) || ' ' || count(distinct request_id) from access_log
           where tenant_id = '${A}' and resource = 'payment' and action = '${action}' and bride_id = '${brideA}'`);
    expect(logged("create")).toBe("9 9");
    expect(logged("read")).toBe("7 7");
  });

  it("numeric is a bare JSON number on the wire, and a string once cast", async () => {
    as(A);
    const jwt = signJwt(SECRET!, { sub: A, role: "authenticated", exp: Math.floor(Date.now() / 1000) + 60 });
    const wire = async (select: string) =>
      (await fetch(`${URL_}/course?id=eq.${courseA}&select=${select}`, { headers: { Authorization: `Bearer ${jwt}` } })).text();
    expect(await wire("agreed_price")).toBe('[{"agreed_price":2400.50}]');
    expect(await wire("agreed_price::text")).toBe('[{"agreed_price":"2400.50"}]');
  });

  it("another tenant sees and changes nothing — refused in the query AND by RLS", async () => {
    as(B);
    await expect(listBrides()).resolves.toEqual([]);
    await expect(getBrideCard(brideA)).resolves.toBeNull();
    await expect(readSessionRecords(sessions.map((s) => s.id))).resolves.toEqual([]);
    await expect(markDone(sessions[2]!.id)).resolves.toStrictEqual({ ok: false });
    await expect(cancel(sessions[2]!.id)).resolves.toStrictEqual({ ok: false });
    await expect(reschedule(sessions[2]!.id, null)).resolves.toStrictEqual({ ok: false });
    await expect(
      upsertSessionRecord({ sessionId: sessions[2]!.id, coveredTopicIds: [], privateNote: "x", needsReviewNote: null }),
    ).resolves.toStrictEqual({ ok: false });
    await expect(
      confirmSchedule({ courseId: courseA, slots: [{ orderIndex: 3, date: daysFromNow(41) as never }], time: "09:00" }),
    ).resolves.toStrictEqual({ ok: false });
    await expect(completeCourse(courseA, { acknowledgedOutstanding: 1000 })).resolves.toStrictEqual({ ok: false });
    await expect(reopenCourse(courseA)).resolves.toStrictEqual({ ok: false });
    expect(sql(`select c.status || ' ' || b.status from course c join bride b on b.id = c.bride_id where c.id = '${courseA}'`)).toBe("active active");
    const curB = sql(`select id from curriculum where tenant_id = '${B}'`);
    await expect(createCourse({ brideId: brideA, curriculumId: curB })).resolves.toEqual({ ok: false, invalid: ["brideId"] });
    const paymentsBefore = sql("select count(*) from payment");
    await expect(
      recordPayment({ courseId: courseA, amount: "1", method: "cash", payer: "bride", paidAt: daysFromNow(-10) }),
    ).resolves.toEqual({ ok: false, invalid: ["courseId"] });
    expect(sql("select count(*) from payment")).toBe(paymentsBefore);
    await expect(getCoursePayments(courseA)).resolves.toBeNull();
    await expect(getFinances()).resolves.toBeNull();
    // RLS alone, on every tenant table, without the tenant filter in the code —
    // which would otherwise hide a broken policy. 42501: no grant to read at all.
    const tables = sql(`select table_name from information_schema.columns join information_schema.tables using (table_schema, table_name)
      where table_schema = 'public' and column_name = 'tenant_id' and table_type = 'BASE TABLE'`).split("\n");
    expect(tables).toEqual(expect.arrayContaining(["bride", "course", "session", "session_record", "payment", "access_log"]));
    const raw = postgrestClient(URL_!, SECRET!, { sub: B, role: "authenticated" });
    for (const table of tables) {
      const { data, error } = await raw.from(table).select("tenant_id").neq("tenant_id", B);
      expect([table, error?.code === "42501" ? [] : (error ?? data)]).toEqual([table, []]);
    }
    await expect(raw.from("instructor").select("id")).resolves.toMatchObject({ error: null, data: [{ id: B }] });
    await expect(getTodayScreen()).resolves.toMatchObject({ risk: [], onTrackCount: 0, sessionsToday: [] });

    expect(sql(`select status || ' ' || coalesce(to_char(scheduled_at, 'YYYY'), '-') from session where id = '${sessions[2]!.id}'`)).toMatch(/^planned 20\d\d$/);
    expect(sql(`select count(*) from session_record where tenant_id = '${B}'`)).toBe("0");
    expect(sql(`select count(*) from access_log where tenant_id = '${B}'`)).toBe("0");
  });

  it("curricula: adds, edits and reorders topics; a genuine duplicate still fails at commit (#11)", async () => {
    as(A);
    const created = await createCurriculum({ name: "מסלול חדש", defaultPrice: "1800.50" });
    if (!created.ok) throw new Error("create failed");
    const id = created.value.id;
    // in parallel: the row lock hands each its own position
    const added = await Promise.all(["א", "ב", "ג", "ד"].map((title) => addTopic({ curriculumId: id, title })));
    expect(added.every((r) => r.ok)).toBe(true);
    const before = (await getCurriculum(id))!;
    expect(before).toMatchObject({ defaultPrice: "1800.50", defaultSessionCount: 8, isArchived: false });
    expect(before.topics.map((t) => t.orderIndex)).toEqual([1, 2, 3, 4]);

    // every position changes hands, so the UPDATE collides with itself midway
    const reversed = before.topics.map((t) => t.id).reverse();
    await expect(reorderTopics({ curriculumId: id, topicIds: reversed })).resolves.toEqual({ ok: true, value: { id } });
    const after = (await getCurriculum(id))!;
    expect(after.topics.map((t) => [t.id, t.orderIndex])).toEqual(reversed.map((t, i) => [t, i + 1]));

    // a stale list is refused, and a duplicate written past the RPC fails
    await expect(reorderTopics({ curriculumId: id, topicIds: reversed.slice(1) })).resolves.toStrictEqual({ ok: false });
    await expect(
      reorderTopics({ curriculumId: id, topicIds: [reversed[0]!, reversed[0]!, reversed[1]!, reversed[2]!] }),
    ).resolves.toStrictEqual({ ok: false });
    const direct = await postgrestClient(URL_!, SECRET!, state.claims)
      .from("curriculum_topic").update({ order_index: 1 }).eq("id", reversed[1]!);
    expect(direct.error?.code).toBe("23505");

    await expect(
      updateTopic({ topicId: reversed[0]!, title: "ערוך", description: "פירוט", estimatedMinutes: 45 }),
    ).resolves.toMatchObject({ ok: true });
    expect((await getCurriculum(id))!.topics[0]).toEqual({
      id: reversed[0], orderIndex: 1, title: "ערוך", description: "פירוט", estimatedMinutes: 45,
    });
  });

  it("curricula: a duplicate is independent both ways, and archiving keeps course provenance (#11)", async () => {
    as(A);
    const source = sql(`select curriculum_id from course where id = '${courseA}'`);
    const bytes = (id: string) =>
      sql(`select c::text from curriculum c where id = '${id}' union all (select t::text from curriculum_topic t where curriculum_id = '${id}' order by id)`);
    const courseBefore = sql(`select c::text from course c where id = '${courseA}'`);

    const original = bytes(source);
    const made = await duplicateCurriculum({ curriculumId: source, name: "עותק" });
    if (!made.ok) throw new Error("duplicate failed");
    const copy = made.value.id;
    const copied = (await getCurriculum(copy))!;
    expect(copied.topics.map((t) => t.title)).toEqual(["א", "ב", "ג"]);
    await updateTopic({ topicId: copied.topics[0]!.id, title: "שונה", description: null, estimatedMinutes: null });
    await addTopic({ curriculumId: copy, title: "נוסף" });
    await reorderTopics({ curriculumId: copy, topicIds: (await getCurriculum(copy))!.topics.map((t) => t.id).reverse() });
    expect(bytes(source)).toBe(original);

    const copyBytes = bytes(copy);
    const src = (await getCurriculum(source))!;
    await updateTopic({ topicId: src.topics[0]!.id, title: "מקור שונה", description: null, estimatedMinutes: 10 });
    await reorderTopics({ curriculumId: source, topicIds: src.topics.map((t) => t.id).reverse() });
    await expect(archiveCurriculum(source)).resolves.toEqual({ ok: true, value: { id: source } });
    expect(bytes(copy)).toBe(copyBytes);

    expect(sql(`select c::text from course c where id = '${courseA}'`)).toBe(courseBefore);
    await expect(getCurriculum(source)).resolves.toMatchObject({ isArchived: true, name: "מסלול" });
    expect((await listCurricula()).map((c) => c.id)).not.toContain(source);
    expect((await listCurricula({ includeArchived: true })).find((c) => c.id === source)).toMatchObject({
      isArchived: true, topicCount: 3,
    });
  });

  it("curricula: another tenant's are unreachable (#11)", async () => {
    const source = sql(`select curriculum_id from course where id = '${courseA}'`);
    const topics = sql(`select string_agg(id::text, ',' order by order_index) from curriculum_topic where curriculum_id = '${source}'`).split(",");
    const all = `select md5(string_agg(t::text, '|' order by id)) from (select id, c::text t from curriculum c where tenant_id = '${A}' union all select id, k::text from curriculum_topic k where tenant_id = '${A}') t`;
    const before = sql(all);
    as(B);
    await expect(getCurriculum(source)).resolves.toBeNull();
    expect((await listCurricula({ includeArchived: true })).map((c) => c.id)).not.toContain(source);
    await expect(addTopic({ curriculumId: source, title: "x" })).resolves.toStrictEqual({ ok: false });
    await expect(updateTopic({ topicId: topics[0]!, title: "x", description: null, estimatedMinutes: null })).resolves.toStrictEqual({ ok: false });
    await expect(reorderTopics({ curriculumId: source, topicIds: topics })).resolves.toStrictEqual({ ok: false });
    await expect(duplicateCurriculum({ curriculumId: source, name: "x" })).resolves.toStrictEqual({ ok: false });
    await expect(archiveCurriculum(source)).resolves.toStrictEqual({ ok: false });
    // past lib/data/, straight at the table with her own tenant_id
    const squat = await postgrestClient(URL_!, SECRET!, state.claims)
      .from("curriculum_topic").insert({ tenant_id: B, curriculum_id: source, order_index: 99, title: "x" });
    expect(squat.error?.code).toBe("23503");
    expect(sql(all)).toBe(before);
    expect(sql(`select count(*) from access_log where tenant_id = '${B}'`)).toBe("0");
  });

  it("completes a course only once the outstanding sessions are acknowledged, archives the bride, and reopens", async () => {
    // Her own tenant: the tests above leave tenant A's bride with several open courses.
    const C = randomUUID();
    as(C);
    await bootstrapInstructor({ fullName: "מדריכה", phone: "050-333-3333", templates, curriculum });
    const curId = sql(`select id from curriculum where tenant_id = '${C}'`);
    const bride = await createBride({ firstName: "רות", weddingDate: WEDDING as never });
    if (!bride.ok) throw new Error("fixture bride");
    const brideC = bride.value.id;
    const course = await createCourse({ brideId: brideC, curriculumId: curId });
    if (!course.ok) throw new Error("fixture course");
    const courseC = course.value.id;
    const confirmed = await confirmSchedule({
      courseId: courseC,
      slots: [1, 2, 3].map((n) => ({ orderIndex: n, date: daysFromNow(42 + n) as never })),
      time: "18:00",
    });
    if (!confirmed.ok) throw new Error("fixture sessions");
    await markDone(confirmed.value.sessionIds[0]!);

    const statuses = () =>
      sql(`select c.status || ' ' || b.status || ' ' || (c.completed_at is not null) from course c join bride b on b.id = c.bride_id where c.id = '${courseC}'`);
    const sessionRows = () => sql(`select md5(string_agg(s::text, '|' order by id)) from session s where course_id = '${courseC}'`);
    const logged = () =>
      Number(sql(`select count(*) from access_log where tenant_id = '${C}' and bride_id = '${brideC}' and resource = 'course' and action = 'update'`));
    const listed = async (status: "active" | "completed") => (await listBrides({ statuses: [status] })).map((b) => b.id);
    const before = sessionRows();

    // one of three is done
    await expect(completeCourse(courseC)).resolves.toStrictEqual({ ok: false, outstandingSessions: 2 });
    await expect(completeCourse(courseC, { acknowledgedOutstanding: 1 })).resolves.toStrictEqual({ ok: false, outstandingSessions: 2 });
    expect(statuses()).toBe("active active false");

    const n = logged();
    await expect(completeCourse(courseC, { acknowledgedOutstanding: 2 })).resolves.toEqual({
      ok: true,
      value: { courseId: courseC, brideArchived: true, outstandingSessions: 2 },
    });
    expect(statuses()).toBe("completed completed true");
    expect(logged()).toBe(n + 1);
    expect(sessionRows()).toBe(before);

    await expect(listed("active")).resolves.toEqual([]);
    await expect(listed("completed")).resolves.toEqual([brideC]);
    await expect(getTodayScreen()).resolves.toMatchObject({ risk: [], onTrackCount: 0, sessionsToday: [] });

    await expect(reopenCourse(courseC)).resolves.toEqual({ ok: true, value: { courseId: courseC } });
    expect(statuses()).toBe("active active false");
    expect(logged()).toBe(n + 2);
    await expect(listed("active")).resolves.toEqual([brideC]);
    await expect(listed("completed")).resolves.toEqual([]);
    const screen = await getTodayScreen();
    expect(screen.risk.length + screen.onTrackCount).toBe(1);
  });

  it("confirming a schedule makes the bride active; cancelled stays, and a retry never brings her back (#68)", async () => {
    const D = randomUUID();
    as(D);
    await bootstrapInstructor({ fullName: "מדריכה", phone: "050-444-4444", templates, curriculum });
    const curId = sql(`select id from curriculum where tenant_id = '${D}'`);
    const slots = [1, 2].map((n) => ({ orderIndex: n, date: daysFromNow(42 + n) as never }));
    const draft = async (brideId: string) => {
      const c = await createCourse({ brideId, curriculumId: curId });
      if (!c.ok) throw new Error("fixture course");
      return c.value.id;
    };
    const confirm = (courseId: string) => confirmSchedule({ courseId, slots, time: "18:00" });
    const state = (courseId: string) =>
      sql(`select c.status || ' ' || b.status || ' ' || (select count(*) from session s where s.course_id = c.id)
           from course c join bride b on b.id = c.bride_id where c.id = '${courseId}'`);
    const activeIds = async () => (await listBrides({ statuses: ["active"] })).map((b) => b.id);

    const cases = await Promise.all(
      (["lead", "completed", "paused", "cancelled"] as const).map(async (status) => {
        const bride = await createBride({ firstName: "רחל", weddingDate: WEDDING as never, status });
        if (!bride.ok) throw new Error("fixture bride");
        return { status, brideId: bride.value.id, courseId: await draft(bride.value.id) };
      }),
    );
    for (const c of cases) expect(state(c.courseId)).toBe(`draft ${c.status} 0`);
    await expect(activeIds()).resolves.toEqual([]);

    for (const { status, brideId, courseId } of cases) {
      const after = status === "cancelled" ? "cancelled" : "active";
      const first = await confirm(courseId);
      expect(first).toMatchObject({ ok: true, value: { brideStatus: after } });
      expect(state(courseId)).toBe(`active ${after} 2`);
      expect(await confirm(courseId)).toEqual(first); // the same sessions, not new ones
      expect(state(courseId)).toBe(`active ${after} 2`);
      expect(
        sql(`select count(*) from access_log where tenant_id = '${D}' and bride_id = '${brideId}' and resource = 'schedule' and action = 'update'`),
      ).toBe("2");
    }
    expect((await activeIds()).sort()).toEqual(cases.slice(0, 3).map((c) => c.brideId).sort());

    // Paused by hand since: a late retry leaves her. No lib/data function sets a status yet.
    const [lead] = cases;
    sql(`update bride set status = 'paused' where id = '${lead!.brideId}'`);
    await expect(confirm(lead!.courseId)).resolves.toMatchObject({ ok: true, value: { brideStatus: "paused" } });
    expect(state(lead!.courseId)).toBe("active paused 2");

    // Archived by completion: the retry is refused. A NEW course brings her back, when confirmed.
    await expect(completeCourse(lead!.courseId, { acknowledgedOutstanding: 2 })).resolves.toMatchObject({ ok: true, value: { brideArchived: true } });
    await expect(confirm(lead!.courseId)).resolves.toStrictEqual({ ok: false });
    expect(state(lead!.courseId)).toBe("completed completed 2");
    const second = await draft(lead!.brideId);
    expect(state(second)).toBe("draft completed 0");

    // A double tap: one set of sessions, the same answer twice.
    const [a, b] = await Promise.all([confirm(second), confirm(second)]);
    expect(a).toEqual(b);
    expect(a).toMatchObject({ ok: true, value: { brideStatus: "active" } });
    expect(state(second)).toBe("active active 2");

    // Another tenant, on a draft it could activate: refused, unlogged, unchanged.
    const third = await draft(cases[1]!.brideId);
    as(B);
    await expect(confirm(third)).resolves.toStrictEqual({ ok: false });
    expect(state(third)).toBe("draft active 0");
    expect(sql(`select count(*) from access_log where tenant_id = '${B}'`)).toBe("0");
  });

  it("the access log holds identifiers only, attributed to the tenant", async () => {
    expect(sql(`select count(*) from access_log a where a::text like '%secret note%'`)).toBe("0");
    expect(sql(`select count(*) from access_log where tenant_id = '${A}' and (actor_kind <> 'instructor' or actor_id <> tenant_id)`)).toBe("0");
    expect(
      sql(`select count(*) from access_log where tenant_id = '${A}' and request_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'`),
    ).toBe("0");
    expect(sql(`select string_agg(distinct resource, ',' order by resource) from access_log where tenant_id = '${A}'`)).toBe(
      "bride,bride_card,course,payment,schedule,session,session_record,today_screen",
    );
  });
});
