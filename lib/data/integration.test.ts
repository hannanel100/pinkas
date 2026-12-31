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
 * Skipped otherwise; wiring it into CI is `qa`'s (ci.yml).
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
    const bride = await createBride({ firstName: "נועה", phone: "054-765-4321", weddingDate: "2036-12-20" as never });
    expect(bride.ok).toBe(true);
    brideA = (bride as { value: { id: string } }).value.id;
    expect(sql(`select phone from bride where id = '${brideA}'`)).toBe("+972547654321");

    const curId = sql(`select id from curriculum where tenant_id = '${A}'`);
    const course = await createCourse({ brideId: brideA, curriculumId: curId, agreedPrice: "2400.50" });
    expect(course.ok).toBe(true);
    courseA = (course as { value: { id: string } }).value.id;
    expect(sql(`select target_end_date || ' ' || agreed_price || ' ' || status || ' ' || jsonb_array_length(curriculum_snapshot->'topics') from course where id = '${courseA}'`))
      .toBe("2036-12-06 2400.50 draft 3");

    const proposal = await recomputeSchedule(courseA, { cadence: { kind: "perWeek", n: 1 } });
    expect(proposal.ok).toBe(true);
    if (!proposal.ok) return;
    expect(sql(`select count(*) from session where course_id = '${courseA}'`)).toBe("0"); // proposes, never writes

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
    const r = await reschedule(s, { date: "2036-11-30" as never, time: "10:15" });
    expect(r.ok).toBe(true);
    expect(sql(`select status from session where id = '${s}'`)).toBe("cancelled");
    expect(
      sql(`select to_char(scheduled_at at time zone 'Asia/Jerusalem', 'YYYY-MM-DD HH24:MI') || ' ' || is_pinned from session where rescheduled_from_session_id = '${s}'`),
    ).toBe("2036-11-30 10:15 true");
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
      confirmSchedule({ courseId: courseA, slots: [{ orderIndex: 3, date: "2036-11-01" as never }], time: "09:00" }),
    ).resolves.toStrictEqual({ ok: false });
    await expect(completeCourse(courseA, { acknowledgedOutstanding: 1000 })).resolves.toStrictEqual({ ok: false });
    await expect(reopenCourse(courseA)).resolves.toStrictEqual({ ok: false });
    expect(sql(`select c.status || ' ' || b.status from course c join bride b on b.id = c.bride_id where c.id = '${courseA}'`)).toBe("active lead");
    const curB = sql(`select id from curriculum where tenant_id = '${B}'`);
    await expect(createCourse({ brideId: brideA, curriculumId: curB })).resolves.toEqual({ ok: false, invalid: ["brideId"] });
    const paymentsBefore = sql("select count(*) from payment");
    await expect(
      recordPayment({ courseId: courseA, amount: "1", method: "cash", payer: "bride", paidAt: "2026-01-01" }),
    ).resolves.toEqual({ ok: false, invalid: ["courseId"] });
    expect(sql("select count(*) from payment")).toBe(paymentsBefore);
    await expect(getCoursePayments(courseA)).resolves.toBeNull();
    await expect(getFinances()).resolves.toBeNull();
    // RLS alone, without the tenant filter in the code
    const raw = await postgrestClient(URL_!, SECRET!, { sub: B, role: "authenticated" }).from("payment").select("id");
    expect(raw).toMatchObject({ error: null, data: [] });
    await expect(getTodayScreen()).resolves.toMatchObject({ risk: [], onTrackCount: 0, sessionsToday: [] });

    expect(sql(`select status || ' ' || coalesce(to_char(scheduled_at, 'YYYY'), '-') from session where id = '${sessions[2]!.id}'`)).toMatch(/^planned 20\d\d$/);
    expect(sql(`select count(*) from session_record where tenant_id = '${B}'`)).toBe("0");
    expect(sql(`select count(*) from access_log where tenant_id = '${B}'`)).toBe("0");
  });

  it("completes a course only once the outstanding sessions are acknowledged, archives the bride, and reopens", async () => {
    // Her own tenant: the tests above leave tenant A's bride with several open courses.
    const C = randomUUID();
    as(C);
    await bootstrapInstructor({ fullName: "מדריכה", phone: "050-333-3333", templates, curriculum });
    const curId = sql(`select id from curriculum where tenant_id = '${C}'`);
    const bride = await createBride({ firstName: "רות", weddingDate: "2036-12-20" as never });
    if (!bride.ok) throw new Error("fixture bride");
    const brideC = bride.value.id;
    const course = await createCourse({ brideId: brideC, curriculumId: curId });
    if (!course.ok) throw new Error("fixture course");
    const courseC = course.value.id;
    const confirmed = await confirmSchedule({
      courseId: courseC,
      slots: [1, 2, 3].map((n) => ({ orderIndex: n, date: `2036-11-0${n + 2}` as never })),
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
    expect(statuses()).toBe("active lead false");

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
