import { defineConfig, devices } from "@playwright/test";

import { FAKE_SUPABASE_URL } from "./e2e/support/session";

/**
 * SDD §17.3 — smoke tests over the four screens in RTL at 375px, plus an
 * automated axe pass for §18.2.
 *
 * 375px is not a breakpoint chosen for coverage; CLAUDE.md says design for it
 * first, literally. Testing at a desktop width would test a layout the product
 * does not target.
 */
const APP = `http://127.0.0.1:${process.env.E2E_PORT ?? 3000}`;

export default defineConfig({
  testDir: "./e2e",
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  reporter: process.env.CI ? "github" : "list",

  use: {
    baseURL: APP,
    trace: "on-first-retry",
    locale: "he-IL",
    timezoneId: "Asia/Jerusalem",
  },

  projects: [
    {
      name: "mobile-rtl",
      // The 3rd-generation SE is the 375px one; plain "iPhone SE" is 320px.
      use: { ...devices["iPhone SE (3rd gen)"] },
    },
  ],

  webServer: [
    {
      // Stands in for Supabase, so the real page runs with a real session
      // cookie. The app itself has no test mode — see the file.
      command: "node e2e/support/fake-supabase.mjs",
      url: `${FAKE_SUPABASE_URL}/health`,
      reuseExistingServer: false,
    },
    {
      command: `pnpm run build && pnpm exec next start -H 127.0.0.1 -p ${new URL(APP).port}`,
      // Not /today: without a session it is an error page, which is not "ready".
      url: `${APP}/manifest.webmanifest`,
      // Never reused: a server already on the port would not be pointed at the
      // fake, and might be pointed at a real project.
      reuseExistingServer: false,
      timeout: 180_000,
      env: { SUPABASE_URL: FAKE_SUPABASE_URL, SUPABASE_ANON_KEY: "e2e-anon-key" },
    },
  ],
});
