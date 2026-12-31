import { renderToStaticMarkup } from "react-dom/server";
import { describe, expect, it } from "vitest";

import type { RiskRow, TodayScreen as Data, TodaySession } from "@/lib/data/today";
import { parseCalendarDate, toHebrewDate } from "@/lib/domain/hebrew-calendar";
import { assessRisk, type CourseRiskInput } from "@/lib/domain/risk";
import { t } from "@/lib/i18n";

import { TodayScreen } from "./index";

/** Expected copy is read from `t`; `lib/i18n`'s own tests pin the Hebrew. */

const TODAY = parseCalendarDate("2026-08-05"); // 22 Av 5786, a Wednesday

const quiet: CourseRiskInput = {
  today: TODAY,
  targetEndDate: parseCalendarDate("2026-11-20"),
  weddingDate: parseCalendarDate("2026-12-04"),
  sessionsRemaining: 0,
  sessionsDone: 1,
  lastDoneOn: null,
  staleCancellations: 0,
};

function risk(n: number, over: Partial<CourseRiskInput>): RiskRow {
  const input = { ...quiet, ...over };
  const assessment = assessRisk(input);
  if (assessment.level === "none") throw new Error("fixture is not at risk");
  return {
    input,
    assessment,
    brideId: `bride-${n}` as RiskRow["brideId"],
    courseId: `course-${n}` as RiskRow["courseId"],
    brideFirstName: `R${n}`,
  };
}

function session(n: number, over: Partial<TodaySession> = {}): TodaySession {
  return {
    sessionId: `session-${n}` as TodaySession["sessionId"],
    courseId: `course-${n}` as TodaySession["courseId"],
    brideId: `bride-${n}` as TodaySession["brideId"],
    brideFirstName: `S${n}`,
    brideLastName: null,
    bridePhone: null,
    orderIndex: 3,
    scheduledAt: "2026-08-05T14:00:00+00:00",
    durationMinutes: 60,
    location: null,
    status: "planned",
    ...over,
  };
}

const data = (over: Partial<Data> = {}): Data => ({
  today: TODAY,
  risk: [risk(1, { staleCancellations: 1 })],
  onTrackCount: 0,
  sessionsToday: [session(2)],
  payments: {
    outstanding: { amount: "2400.00", currency: "ILS" },
    openCourseCount: 3,
    openBrideCount: 3,
    otherCurrencyPaymentCount: 0,
  },
  ...over,
});

const render = (over?: Partial<Data>) => renderToStaticMarkup(<TodayScreen data={data(over)} />);
const text = (html: string) => html.replace(/<[^>]+>/g, "");

describe("<TodayScreen>", () => {
  it("puts risk before sessions before money, whatever is in them", () => {
    for (const over of [{}, { risk: [] }, { sessionsToday: [] }]) {
      const html = render(over);
      const first = html.indexOf(over.risk ? t.today.allClear(1) : t.risk.sectionLabel);
      const second = html.indexOf(t.today.sessionsLabel);
      const third = html.indexOf(t.today.paymentsLabel);
      expect(first).toBeGreaterThan(-1);
      expect(second).toBeGreaterThan(first);
      expect(third).toBeGreaterThan(second);
    }
  });

  it("colours only what is inside the risk section", () => {
    const html = render();
    const end = html.indexOf("</section>");
    expect(html.slice(0, end)).toMatch(/risk-2/);
    expect(html.slice(end)).not.toMatch(/risk-[123]/);
    expect(render({ risk: [] })).not.toMatch(/-risk-[123]/);
  });

  it("dates the screen with the weekday and the Hebrew date", () => {
    expect(text(render())).toContain(t.today.dateLine(3, toHebrewDate(TODAY)));
  });

  it("states an empty day once: in the all-clear, or under the sessions label", () => {
    const both = render({ risk: [], sessionsToday: [] });
    expect(text(both)).toContain(t.today.allClear(0));
    expect(both).not.toContain("sessions-heading");
    expect(text(render({ sessionsToday: [] }))).toContain(t.today.noSessions);
  });

  it("leaves out what a session does not have", () => {
    const row = (over: Partial<TodaySession>) => text(render({ sessionsToday: [session(2, over)] }));
    expect(row({})).toContain(`S2${t.today.sessionNumber(3)}`);
    expect(row({})).not.toMatch(/null|undefined/);
    expect(row({ brideLastName: "L", location: "X" })).toContain(`S2 L${t.today.sessionNumber(3)} · X`);
    expect(row({})).not.toContain(t.today.sessionDone);
    expect(row({ status: "done" })).toContain(t.today.sessionDone);
  });

  it("sets the time and the sum in a Metric, in Israeli time", () => {
    const html = render();
    expect(html).toMatch(/<bdi dir="ltr"[^>]*>17:00<\/bdi>/);
    expect(html).toMatch(/<bdi dir="ltr"[^>]*>₪2,400<\/bdi>/);
  });

  it("keeps the money block at zero, and says what the sum leaves out", () => {
    const payments = data().payments;
    const zero = text(
      render({ payments: { ...payments, outstanding: { amount: "0.00", currency: "ILS" }, openBrideCount: 0 } }),
    );
    expect(zero).toContain(`₪0${t.today.openPayments(0)}`);
    expect(zero).not.toContain(t.today.otherCurrencyPayments(2));
    expect(text(render({ payments: { ...payments, otherCurrencyPaymentCount: 2 } }))).toContain(
      t.today.otherCurrencyPayments(2),
    );
  });
});
