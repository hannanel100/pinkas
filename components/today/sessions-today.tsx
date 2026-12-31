import Link from "next/link";

import { Metric, SectionLabel } from "@/components/ui";
import type { TodaySession } from "@/lib/data/today";
import { formatClock, t } from "@/lib/i18n";

/** Today's sessions, in time order as the query returns them (plate 01). */
export function SessionsToday({
  sessions,
}: {
  readonly sessions: readonly TodaySession[];
}) {
  return (
    <section aria-labelledby="sessions-heading">
      <SectionLabel
        id="sessions-heading"
        label={t.today.sessionsLabel}
        // The sentence below says it better than a 0 beside the label.
        count={sessions.length || undefined}
      />
      {sessions.length === 0 ? (
        <p className="text-sm">{t.today.noSessions}</p>
      ) : (
        <ul>
          {sessions.map((session) => (
            <SessionRow key={session.sessionId} session={session} />
          ))}
        </ul>
      )}
    </section>
  );
}

/**
 * One session. The whole row opens the bride's card.
 *
 * Plate 01 draws "תזכורת" at the inline end of this row. It is not here yet:
 * the message comes from her stored template and carries her name (§14.2), and
 * `today_screen` returns neither. Until it does, the row shows nothing in that
 * place rather than a control that cannot do what it says (#21).
 */
function SessionRow({ session }: { readonly session: TodaySession }) {
  const name = [session.brideFirstName, session.brideLastName]
    .filter(Boolean)
    .join(" ");
  return (
    <li className="border-wire relative mb-[7px] flex min-h-11 items-center gap-[11px] border px-[11px] py-2.5">
      <time dateTime={session.scheduledAt} className="text-graphite shrink-0 text-xs">
        <Metric>{formatClock(new Date(session.scheduledAt))}</Metric>
      </time>
      <div className="min-w-0 grow wrap-anywhere">
        <p className="text-sm font-semibold">
          <Link
            href={`/brides/${session.brideId}`}
            prefetch={false}
            className="after:absolute after:inset-0"
          >
            {name}
          </Link>
        </p>
        <p className="text-graphite text-[0.71875rem]">
          {t.today.sessionNumber(session.orderIndex)}
          {session.location ? (
            <>
              {" · "}
              <bdi>{session.location}</bdi>
            </>
          ) : null}
        </p>
      </div>
      {session.status === "done" ? (
        <p className="text-graphite shrink-0 text-[0.6875rem]">{t.today.sessionDone}</p>
      ) : null}
    </li>
  );
}
