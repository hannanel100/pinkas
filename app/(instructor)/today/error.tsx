"use client";

// The catalog directly, not the `@/lib/i18n` barrel: this is the one client
// component on the route, and the barrel reaches the Hebrew calendar library.
import { he as t } from "@/lib/i18n/he";

/**
 * Today could not be loaded. Says that the check did not happen, because a
 * blank page would read as the all-clear (§8.5). Shows nothing of the error.
 *
 * The retry is a plain link: a full reload also works when the failure was the
 * script or the connection.
 */
export default function TodayError() {
  return (
    <main className="bg-screen mx-auto min-h-dvh w-full max-w-md">
      <header className="border-wire-soft border-b px-4 pt-3.5 pb-3">
        <h1 className="font-title text-xl leading-tight">{t.today.title}</h1>
      </header>
      <div className="px-4 pt-3.5">
        <p role="alert" className="text-sm font-semibold">
          {t.today.loadFailed}
        </p>
        {/* eslint-disable-next-line @next/next/no-html-link-for-pages -- a full reload is the point */}
        <a
          href="/today"
          className="border-ink mt-4 inline-flex min-h-11 items-center border px-4 text-sm font-semibold"
        >
          {t.today.retry}
        </a>
      </div>
    </main>
  );
}
