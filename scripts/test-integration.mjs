#!/usr/bin/env node
/**
 * Runs lib/data/integration.test.ts and fails unless every test in it ran.
 *
 * The suite skips itself when PINKAS_IT_* is not set, so that `pnpm run test`
 * works without a database — and Vitest exits 0 on a skipped suite. Here a
 * skip means the isolation proof did not happen, so it is a failure. Judging
 * the report, rather than the variables, also catches an `it.skip`, an
 * `it.todo` and an `it.only` that silences its neighbours.
 *
 * Start the database with scripts/integration-stack.sh. Extra arguments go to
 * Vitest, e.g. `--testTimeout=60000` where psql is slow to start.
 */
import { spawnSync } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("..", import.meta.url));
const dir = mkdtempSync(join(tmpdir(), "pinkas-it-"));
const reportPath = join(dir, "report.json");

try {
  const run = spawnSync(
    process.execPath,
    [
      join(root, "node_modules/vitest/vitest.mjs"),
      "run",
      "lib/data/integration.test.ts",
      "--reporter=verbose",
      "--reporter=json",
      `--outputFile.json=${reportPath}`,
      ...process.argv.slice(2),
    ],
    { cwd: root, stdio: "inherit" },
  );
  if (run.status !== 0) process.exitCode = run.status ?? 1;
  else {
    const tests = JSON.parse(readFileSync(reportPath, "utf8")).testResults.flatMap((f) => f.assertionResults);
    const notRun = tests.filter((t) => t.status !== "passed");
    if (tests.length === 0 || notRun.length > 0) {
      console.error(`error: ${notRun.length} of ${tests.length} integration tests did not run:`);
      for (const t of notRun) console.error(`  ${t.status}: ${t.fullName}`);
      console.error("Set PINKAS_IT_* (scripts/integration-stack.sh prints them); a skip is a failure here.");
      process.exitCode = 1;
    } else console.log(`integration suite passed: ${tests.length} of ${tests.length} tests ran`);
  }
} finally {
  rmSync(dir, { recursive: true, force: true });
}
