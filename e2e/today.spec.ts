import { expect, test, type Page } from "@playwright/test";

import { signIn } from "./support/session";

/**
 * The Today screen (#15) as a browser gets it: the real route, the real data
 * function and a real session cookie, against `support/fake-supabase.mjs`.
 */

const TODAY_RPC = "POST /rest/v1/rpc/today_screen";

async function overflow(page: Page) {
  return page.evaluate(
    () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
  );
}

/** What iOS and Android text zoom do: every font size, whatever its unit. */
async function doubleText(page: Page) {
  await page.evaluate(() => {
    const all = [...document.querySelectorAll<HTMLElement>("body *")];
    const sizes = all.map((el) => parseFloat(getComputedStyle(el).fontSize));
    all.forEach((el, i) => (el.style.fontSize = `${sizes[i]! * 2}px`));
  });
}

test("risk, then sessions, then money, from one query", async ({ page, context, baseURL }) => {
  const databaseCalls = await signIn(context, "full");
  const requested: string[] = [];
  page.on("request", (r) => requested.push(r.url()));

  const response = await page.goto("/today", { waitUntil: "networkidle" });
  expect(response?.status()).toBe(200);
  expect(page.viewportSize()?.width).toBe(375);

  const headings = page.getByRole("heading", { level: 2 });
  await expect(headings).toHaveText([/^דורש תשומת לב\s*3$/, /^מפגשים היום\s*2$/, "תשלומים פתוחים"]);
  const tops = await page
    .locator("main section")
    .evaluateAll((els) => els.map((el) => el.getBoundingClientRect().top));
  expect(tops).toHaveLength(3);
  expect(tops).toEqual([...tops].sort((a, b) => a - b));

  // Invariant 10, and invariant 3: the browser talks to the app only, and
  // nothing it does afterwards (a prefetch, say) reads the database again.
  expect(await databaseCalls()).toEqual([TODAY_RPC]);
  expect(requested.filter((u) => !u.startsWith(baseURL!))).toEqual([]);
  expect(requested.filter((u) => /\/(brides|finances)\b/.test(u))).toEqual([]);
});

test("every risk row says why and how long, most severe first", async ({ page, context }) => {
  await signIn(context, "full");
  await page.goto("/today");
  const rows = page.locator("section[aria-labelledby=risk-heading] li");
  await expect(rows).toHaveText([
    /נועה.*4 מפגשים נותרו · לא ייגמר בזמן.*18 יום/,
    /שירה.*מפגש בוטל ולא תוזמן מחדש.*9 ימים/,
    /תמר.*אין מפגש מזה 22 יום.*24 יום/,
  ]);
  await expect(rows.first().locator("bdi")).toHaveAttribute("dir", "ltr");
});

test("nothing at risk is the §8.5 sentence, and the sessions still follow", async ({ page, context }) => {
  await signIn(context, "allClear");
  await page.goto("/today");
  await expect(page.locator("main section").first()).toHaveText("הכל בזמן. 2 מפגשים היום.");
  await expect(page.locator("section[aria-labelledby=sessions-heading] li")).toHaveCount(2);
});

test("a day with no sessions says so once", async ({ page, context }) => {
  await signIn(context, "noSessions");
  await page.goto("/today");
  await expect(page.getByText("אין מפגשים היום.")).toHaveCount(1);
  await expect(page.getByText("אין תשלומים פתוחים")).toBeVisible();
});

test("an account with nothing in it is all clear, said once", async ({ page, context }) => {
  await signIn(context, "empty");
  await page.goto("/today");
  await expect(page.getByText(/אין מפגשים היום\./)).toHaveCount(1);
  await expect(page.locator("main section").first()).toHaveText("הכל בזמן. אין מפגשים היום.");
});

test("money is one number, and the tap leads to the detail", async ({ page, context }) => {
  await signIn(context, "full");
  await page.goto("/today");
  const money = page.locator("section[aria-labelledby=payments-heading]");
  await expect(money.locator("bdi")).toHaveText(["₪2,400"]);
  await money.click();
  await expect(page).toHaveURL(/\/finances$/);
});

for (const scenario of ["full", "stress"]) {
  test(`${scenario}: fits 375px, also with text at 200%, and every target is 44px`, async ({ page, context }) => {
    await signIn(context, scenario);
    await page.goto("/today");
    expect(await overflow(page)).toBe(0);
    // Each link is stretched over its row, so the row is the target.
    const heights = await page
      .locator("main a")
      .evaluateAll((els) => els.map((el) => el.closest("li, section")!.getBoundingClientRect().height));
    expect(heights.length).toBeGreaterThan(3);
    expect(Math.min(...heights)).toBeGreaterThanOrEqual(44);
    await doubleText(page);
    expect(await overflow(page)).toBe(0);
  });
}

test("without a session it shows no data and does not claim all is clear", async ({ page }) => {
  await page.goto("/today");
  await expect(page.getByRole("alert").filter({ hasText: "המסך לא נטען" })).toBeVisible();
  await expect(page.locator("html")).toHaveAttribute("dir", "rtl");
  await expect(page.locator("main section")).toHaveCount(0);
  await expect(page.getByText("הכל בזמן")).toHaveCount(0);
});

test.describe("before any script has run", () => {
  test.use({ javaScriptEnabled: false });

  test("the screen is complete and its rows can be opened", async ({ page, context }) => {
    await signIn(context, "full");
    await page.goto("/today");
    await expect(page.locator("main section")).toHaveCount(3);
    await page.locator("section[aria-labelledby=risk-heading] li").first().click();
    await expect(page).toHaveURL(/\/brides\/[0-9a-z-]+$/);
  });
});
