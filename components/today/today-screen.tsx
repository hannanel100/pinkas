import { RiskList } from "@/components/risk";
import type { TodayScreen as TodayScreenData } from "@/lib/data/today";
import { dayOfWeek, toHebrewDate } from "@/lib/domain/hebrew-calendar";
import { t } from "@/lib/i18n";

import { PaymentsSummary } from "./payments-summary";
import { SessionsToday } from "./sessions-today";

/**
 * Plate 01 — Today. Presentational: everything on the screen is a function of
 * `data`, so it renders from a fixture exactly as it does from the database.
 *
 * Risk, then today's sessions, then money. The order is the design argument
 * (note a1): she already remembers today's meeting; the bride about to get
 * stuck is the one she does not. Do not reorder it into a calendar.
 */
export function TodayScreen({ data }: { readonly data: TodayScreenData }) {
  const { today, risk, sessionsToday, payments } = data;
  // With nobody at risk, the §8.5 sentence already states the session count.
  const allClear = risk.length === 0;

  return (
    <main className="bg-screen mx-auto min-h-dvh w-full max-w-md">
      <header className="border-wire-soft border-b px-4 pt-3.5 pb-3">
        <h1 className="font-title text-xl leading-tight">{t.today.title}</h1>
        <p className="text-graphite mt-0.5 text-xs">
          {t.today.dateLine(dayOfWeek(today), toHebrewDate(today))}
        </p>
      </header>

      <div className="grid grid-cols-[minmax(0,1fr)] gap-[18px] px-4 pt-3.5 pb-6">
        <RiskList
          sessionsToday={sessionsToday.length}
          items={risk.map((row) => ({
            id: row.courseId,
            name: row.brideFirstName,
            assessment: row.assessment,
            href: `/brides/${row.brideId}`,
          }))}
        />
        {allClear && sessionsToday.length === 0 ? null : (
          <SessionsToday sessions={sessionsToday} />
        )}
        <PaymentsSummary payments={payments} />
      </div>
    </main>
  );
}
