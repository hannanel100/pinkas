#!/usr/bin/env node
/**
 * The two Supabase endpoints the Today screen touches, for Playwright:
 * `/auth/v1/user` (which `getClaims` asks to verify a token) and
 * `/rest/v1/rpc/today_screen`. It answers with the documents below and records
 * every `/rest/v1` call per user, so a test can count the queries a page made.
 *
 * This is the whole test seam. The app has no mock branch and no bypass flag:
 * it trusts whichever Supabase its environment names, and here that is this
 * process, on the loopback interface. Every name in here is invented.
 */
import { createServer } from "node:http";

const port = Number(process.env.E2E_SUPABASE_PORT ?? 54329);

const addDays = (date, n) =>
  new Date(Date.parse(`${date}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10);
const id = (kind, n) => `${kind.repeat(8)}-0000-4000-8000-${String(n).padStart(12, "0")}`;

const course = (today, n, first, over) => ({
  course_id: id("c", n), bride_id: id("b", n), bride_first_name: first, bride_last_name: null,
  sessions_remaining: 0, sessions_done: 1, last_done_at: null, last_done_on: addDays(today, -5),
  stale_cancellations: 0, target_end_date: addDays(today, 90), wedding_date: addDays(today, 104),
  ...over,
});
const session = (today, n, utc, first, last, over) => ({
  session_id: id("d", n), course_id: id("c", n), bride_id: id("b", n),
  bride_first_name: first, bride_last_name: last, bride_phone: "+972500000000",
  order_index: 3, scheduled_at: `${today}T${utc}:00+00:00`, duration_minutes: 60,
  location: "אצלי", status: "planned", ...over,
});
const money = (total, brides, over) => ({
  currency: "ILS", outstanding_total: total, open_course_count: brides,
  open_bride_count: brides, other_currency_payment_count: 0, ...over,
});

const critical = (today, n, name) =>
  course(today, n, name, { sessions_remaining: 4, target_end_date: addDays(today, 18), wedding_date: addDays(today, 32) });
const high = (today, n, name) =>
  course(today, n, name, { stale_cancellations: 1, target_end_date: addDays(today, 9), wedding_date: addDays(today, 23) });
const medium = (today, n, name) =>
  course(today, n, name, { last_done_on: addDays(today, -22), target_end_date: addDays(today, 24), wedding_date: addDays(today, 38) });

const twoSessions = (today) => [
  session(today, 11, "15:00", "אביגיל", "פרץ"),
  session(today, 12, "18:30", "רחלי", "מזרחי", { order_index: 7, location: "זום", bride_phone: null }),
];

const LONG = "אלישבע־מרים";
const scenarios = {
  full: (today) => ({
    // Least severe first: the ranking is the app's job, not the database's.
    courses: [medium(today, 3, "תמר"), high(today, 2, "שירה"), critical(today, 1, "נועה")],
    sessions_today: twoSessions(today),
    payments: money("2400.00", 3),
  }),
  allClear: (today) => ({
    courses: [course(today, 1, "נועה", {})],
    sessions_today: twoSessions(today),
    payments: money("2400.00", 3),
  }),
  noSessions: (today) => ({
    courses: [critical(today, 1, "נועה")],
    sessions_today: [],
    payments: money("0.00", 0),
  }),
  empty: () => ({ courses: [], sessions_today: [], payments: money("0.00", 0) }),
  stress: (today) => ({
    courses: [
      // Deadline passed, with sessions still open.
      course(today, 1, `${LONG} חיה־מושקא`, { sessions_remaining: 12, target_end_date: addDays(today, -6), wedding_date: addDays(today, 8) }),
      ...Array.from({ length: 6 }, (_, i) => critical(today, 20 + i, `${LONG} ${i + 1}`)),
      // No wedding date and no deadline.
      course(today, 2, "Alexandra-Konstantina", { stale_cancellations: 3, target_end_date: null, wedding_date: null }),
      medium(today, 3, "אבגדהוזחטיכלמנסעפצקרשתאבגדהוזחטיכלמנסעפצקרשת"),
      // Wedding passed, course left open.
      course(today, 4, "תמר", { target_end_date: addDays(today, -20), wedding_date: addDays(today, -6) }),
      course(today, 5, "שירה", { target_end_date: addDays(today, 5), wedding_date: addDays(today, 19) }),
    ],
    sessions_today: [
      session(today, 11, "07:15", LONG, "אבוחצירא־רוזנבלום־ויסברג", { status: "done", location: "רחוב הרב עובדיה יוסף 118, כניסה ב׳, קומה 3, דירה 14, ירושלים" }),
      session(today, 12, "12:00", "נועה", null, { location: null, bride_phone: null }),
      session(today, 13, "18:30", "Alexandra-Konstantina", "Papadopoulou", { order_index: 12, location: "Zoom (link in email)" }),
    ],
    payments: money("1234567.50", 14, { other_currency_payment_count: 2 }),
  }),
};

const claimsOf = (req) => {
  try {
    const token = (req.headers.authorization ?? "").replace(/^Bearer /, "");
    return JSON.parse(Buffer.from(token.split(".")[1] ?? "", "base64url").toString());
  } catch {
    return {};
  }
};

const calls = new Map();

createServer(async (req, res) => {
  const url = new URL(req.url ?? "/", "http://fake");
  const reply = (status, body) =>
    res.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body));
  let body = "";
  for await (const chunk of req) body += chunk;

  if (url.pathname === "/health") return reply(200, {});
  if (url.pathname === "/calls") return reply(200, calls.get(url.searchParams.get("sub")) ?? []);

  const { sub, scenario } = claimsOf(req);
  if (!sub) return reply(401, { message: "no session" });
  if (url.pathname === "/auth/v1/user") return reply(200, { id: sub, aud: "authenticated" });
  if (url.pathname.startsWith("/rest/v1/")) {
    calls.set(sub, [...(calls.get(sub) ?? []), `${req.method} ${url.pathname}`]);
    const build = scenarios[scenario];
    if (url.pathname === "/rest/v1/rpc/today_screen" && build) {
      const today = JSON.parse(body).p_today;
      return reply(200, { today, timezone: "Asia/Jerusalem", ...build(today) });
    }
  }
  return reply(500, { code: "XX000", message: "fake-supabase: no such call or scenario" });
}).listen(port, "127.0.0.1");
