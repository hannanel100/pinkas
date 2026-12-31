import { randomUUID } from "node:crypto";

import type { BrowserContext } from "@playwright/test";

export const FAKE_SUPABASE_URL = `http://127.0.0.1:${process.env.E2E_SUPABASE_PORT ?? 54329}`;

const b64url = (value: unknown) => Buffer.from(JSON.stringify(value)).toString("base64url");

/**
 * Signs a browser in against `fake-supabase.mjs`, by writing the cookie
 * `@supabase/ssr` would have written. The token is unsigned: only the fake
 * accepts it, because `lib/data/context.ts` has every token verified by the
 * Supabase it is configured with.
 *
 * `scenario` picks the document `today_screen` returns. The returned function
 * lists the database calls made with this session.
 */
export async function signIn(context: BrowserContext, scenario: string) {
  const sub = randomUUID();
  const exp = Math.floor(Date.now() / 1000) + 3600;
  const token = `${b64url({ alg: "HS256", typ: "JWT" })}.${b64url({
    sub,
    role: "authenticated",
    aud: "authenticated",
    exp,
    scenario,
  })}.${Buffer.from("fake").toString("base64url")}`;
  const session = {
    access_token: token,
    refresh_token: "fake",
    token_type: "bearer",
    expires_in: 3600,
    expires_at: exp,
    user: { id: sub },
  };
  await context.addCookies([
    { name: "sb-127-auth-token", value: `base64-${b64url(session)}`, domain: "127.0.0.1", path: "/" },
  ]);
  return async (): Promise<string[]> =>
    (await fetch(`${FAKE_SUPABASE_URL}/calls?sub=${sub}`)).json() as Promise<string[]>;
}
