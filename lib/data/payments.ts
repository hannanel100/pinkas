import "server-only";

import { tryParseCalendarDate, type CalendarDate } from "@/lib/domain/hebrew-calendar";

import { COURSE_STATUSES, PAYERS, PAYMENT_METHODS, type CourseStatus } from "./brides";
import { defineMutation, defineRead, ok, type FormResult } from "./context";
import {
  balanceOf,
  outstandingTotal,
  standingOf,
  toHundredths,
  type Balance,
  type PaymentStanding,
} from "./internal/balance";
import { fail } from "./internal/errors";
import { parseUuid, type Uuid } from "./internal/ids";
import {
  asRow,
  asRows,
  currencyField,
  embeddedMany,
  embeddedOne,
  enumField,
  optionalDateField,
  optionalDecimalField,
  optionalStringField,
  parseDecimal,
  stringField,
  uuidField,
  type Money,
  type Row,
} from "./internal/values";

/**
 * Payments — recording one (F1) and who owes what (F2). SDD §3.8.
 *
 * What counts as a debt is decided in `internal/balance.ts` and nowhere else.
 * Payments are many per course, each with its own payer, and are summed
 * whoever paid: nothing here assumes one payer, so a religious council paying
 * part (F3) is a screen.
 *
 * Every query carries `tenant_id = ctx.tenantId` as well as being held to it
 * by RLS. A payment row names a bride through its course, so every function
 * here is `per-bride`.
 */

export type PaymentMethod = (typeof PAYMENT_METHODS)[number];
export type Payer = (typeof PAYERS)[number];
export type { Balance, Debt, PaymentStanding } from "./internal/balance";

/* ── recordPayment ───────────────────────────────────────────────────────── */

/**
 * No `id` (the database generates it) and no currency: the payment is recorded
 * in the instructor's currency, the one the agreed price is read in.
 */
export type NewPayment = {
  readonly courseId: string;
  /** Decimal string, greater than zero, at most two fraction digits. */
  readonly amount: string;
  readonly method: string;
  readonly payer: string;
  /** `YYYY-MM-DD`. May be in the future — a post-dated cheque. */
  readonly paidAt: string;
  readonly receiptNumber?: string | null;
  readonly id?: never;
  readonly tenantId?: never;
};

export type NewPaymentField = "courseId" | "amount" | "method" | "payer" | "paidAt";

const RECORD = "payment.insert";
const MAX_RECEIPT = 100;

function oneOf<const T extends string>(value: unknown, allowed: readonly T[]): T | null {
  return allowed.find((a) => a === value) ?? null;
}

/**
 * Records a payment against one of her courses, in any status: a deposit can
 * precede the schedule, and money can arrive after a cancellation.
 *
 * The course is looked up first, tenant-scoped. That lookup is the refusal:
 * `payment.course_id` alone references any tenant's course, and foreign keys
 * bypass RLS, so the insert by itself would succeed. "Not found" and "another
 * tenant's" are the same answer.
 */
export const recordPayment = defineMutation(
  { resource: "payment", action: "create", subjects: "per-bride" },
  async (ctx, input: NewPayment): Promise<FormResult<{ id: Uuid }, NewPaymentField>> => {
    const courseId = parseUuid(input.courseId);
    const amount = parseDecimal(input.amount);
    const method = oneOf(input.method, PAYMENT_METHODS);
    const payer = oneOf(input.payer, PAYERS);
    const paidAt = typeof input.paidAt === "string" ? tryParseCalendarDate(input.paidAt) : null;
    const positive = amount !== null && toHundredths(amount) > 0n;

    if (!courseId || !positive || !method || !payer || !paidAt) {
      const invalid: NewPaymentField[] = [];
      if (!courseId) invalid.push("courseId");
      if (!positive) invalid.push("amount");
      if (!method) invalid.push("method");
      if (!payer) invalid.push("payer");
      if (!paidAt) invalid.push("paidAt");
      return { ok: false, invalid };
    }

    const course = await ctx.db
      .from("course")
      .select("id, bride!inner(id), instructor!inner(currency)")
      .eq("id", courseId)
      .eq("tenant_id", ctx.tenantId)
      .is("deleted_at", null)
      .eq("bride.tenant_id", ctx.tenantId)
      .is("bride.deleted_at", null)
      .maybeSingle();
    if (course.error) fail(`${RECORD}.course`, course.error);
    if (!course.data) return { ok: false, invalid: ["courseId"] };
    const c = asRow(RECORD, course.data);

    // Built field by field: nothing from `input` is spread.
    const { data, error } = await ctx.db
      .from("payment")
      .insert({
        tenant_id: ctx.tenantId,
        course_id: courseId,
        amount, // a string: PostgREST casts it to numeric without a float
        currency: currencyField(RECORD, embeddedOne(RECORD, c, "instructor"), "currency"),
        method,
        payer,
        paid_at: paidAt,
        receipt_number: String(input.receiptNumber ?? "").trim().slice(0, MAX_RECEIPT) || null,
      })
      .select("id")
      .single();
    if (error) fail(RECORD, error);
    ctx.subject(uuidField(RECORD, embeddedOne(RECORD, c, "bride"), "id"));
    return ok({ id: uuidField(RECORD, asRow(RECORD, data), "id") });
  },
);

/* ── Reading ─────────────────────────────────────────────────────────────── */

export type PaymentLine = {
  readonly id: Uuid;
  readonly amount: Money;
  readonly method: PaymentMethod;
  readonly payer: Payer;
  readonly paidAt: CalendarDate;
  readonly receiptNumber: string | null;
  /** Whether it reduces the debt today, and if not, why. */
  readonly standing: PaymentStanding;
};

export type CourseBalance = Balance & {
  readonly courseId: Uuid;
  readonly courseStatus: CourseStatus;
  readonly brideId: Uuid;
  readonly brideFirstName: string;
  readonly brideLastName: string | null;
};

export type CoursePayments = CourseBalance & {
  /** Newest first. */
  readonly payments: readonly PaymentLine[];
};

export type Finances = {
  /** The number on Today, from the same definition. */
  readonly outstanding: Money;
  /** Active and completed courses, nearest deadline first. */
  readonly courses: readonly CourseBalance[];
};

// Money is cast to text: PostgREST writes `numeric` as a bare JSON number,
// which JSON.parse would turn into a float.
const BALANCE_SELECT = `
  id, status, agreed_price::text,
  bride!inner(id, first_name, last_name),
  instructor!inner(currency),
  payment(id, amount::text, currency, method, payer, paid_at, receipt_number)`;

function parseCourse(op: string, row: Row, today: CalendarDate): CoursePayments {
  const bride = embeddedOne(op, row, "bride");
  const currency = currencyField(op, embeddedOne(op, row, "instructor"), "currency");
  const status = enumField(op, row, "status", COURSE_STATUSES);

  const payments = embeddedMany(op, row, "payment")
    .map((p): PaymentLine => {
      const paidAt = optionalDateField(op, p, "paid_at");
      const amount = optionalDecimalField(op, p, "amount");
      if (paidAt === null || amount === null) fail(op, { code: "shape" });
      const money = { amount, currency: currencyField(op, p, "currency") };
      return {
        id: uuidField(op, p, "id"),
        amount: money,
        method: enumField(op, p, "method", PAYMENT_METHODS),
        payer: enumField(op, p, "payer", PAYERS),
        paidAt,
        receiptNumber: optionalStringField(op, p, "receipt_number"),
        standing: standingOf({ amount: money, paidAt }, currency, today),
      };
    })
    .sort((a, b) => (a.paidAt === b.paidAt ? (a.id < b.id ? -1 : 1) : a.paidAt < b.paidAt ? 1 : -1));

  return {
    courseId: uuidField(op, row, "id"),
    courseStatus: status,
    brideId: uuidField(op, bride, "id"),
    brideFirstName: stringField(op, bride, "first_name"),
    brideLastName: optionalStringField(op, bride, "last_name"),
    ...balanceOf({
      status,
      agreedPrice: optionalDecimalField(op, row, "agreed_price"),
      currency,
      payments,
      today,
    }),
    payments,
  };
}

const FINANCES = "payment.finances";

/**
 * Who owes what: every active or completed course with its balance, and the
 * total behind Today's one number. The caller filters on `debt.state`; courses
 * with no agreed price are in the list, not hidden. Logs one row per bride.
 *
 * `null` when she has no such course.
 */
export const getFinances = defineRead(
  { resource: "payment", subjects: "per-bride" },
  async (ctx): Promise<Finances | null> => {
    const { data, error } = await ctx.db
      .from("course")
      .select(BALANCE_SELECT)
      .eq("tenant_id", ctx.tenantId)
      .is("deleted_at", null)
      .in("status", ["active", "completed"])
      .eq("bride.tenant_id", ctx.tenantId)
      .is("bride.deleted_at", null)
      .eq("payment.tenant_id", ctx.tenantId)
      .is("payment.deleted_at", null)
      .order("target_end_date", { ascending: true, nullsFirst: false })
      .order("id");
    if (error) fail(FINANCES, error);

    const rows = asRows(FINANCES, data);
    if (rows.length === 0) return null;
    const courses = rows.map((row): CourseBalance => {
      const { payments, ...balance } = parseCourse(FINANCES, row, ctx.today);
      void payments; // the list carries balances; the lines are one tap further
      return balance;
    });
    ctx.subject(...courses.map((c) => c.brideId));
    return {
      outstanding: outstandingTotal(courses.map((c) => c.debt), courses[0]!.paid.currency),
      courses,
    };
  },
);

const COURSE = "payment.course";

/**
 * One course's balance with every payment behind it. Any status: a draft with
 * a deposit is readable, and its debt says `not_due`. `null` when the id is
 * not one of her courses.
 */
export const getCoursePayments = defineRead(
  { resource: "payment", subjects: "per-bride" },
  async (ctx, courseId: string): Promise<CoursePayments | null> => {
    const id = parseUuid(courseId);
    if (!id) return null;
    const { data, error } = await ctx.db
      .from("course")
      .select(BALANCE_SELECT)
      .eq("id", id)
      .eq("tenant_id", ctx.tenantId)
      .is("deleted_at", null)
      .eq("bride.tenant_id", ctx.tenantId)
      .is("bride.deleted_at", null)
      .eq("payment.tenant_id", ctx.tenantId)
      .is("payment.deleted_at", null)
      .maybeSingle();
    if (error) fail(COURSE, error);
    if (!data) return null;
    const course = parseCourse(COURSE, asRow(COURSE, data), ctx.today);
    ctx.subject(course.brideId);
    return course;
  },
);
