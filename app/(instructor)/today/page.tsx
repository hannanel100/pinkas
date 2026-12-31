import { TodayScreen } from "@/components/today";
import { getTodayScreen } from "@/lib/data/today";

/**
 * Plate 01 — Today. SDD §12.1.
 *
 * `getTodayScreen` is the only data call on this route (invariant 10). If the
 * screen needs something it does not return, change that query; do not add a
 * second one here.
 *
 * There is no sign-in yet (#10). Without a session the call throws before it
 * reaches the database, and `error.tsx` renders: no data, no redirect to a
 * page that does not exist. #10 decides where an unauthenticated visit goes.
 */

// Per request, never prerendered: it is one instructor's data, and the build
// has neither a session nor a database.
export const dynamic = "force-dynamic";

export default async function TodayPage() {
  return <TodayScreen data={await getTodayScreen()} />;
}
