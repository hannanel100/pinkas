# `lib/data/` — the single door to the database

**Owning agent:** `backend` · **Design:** SDD §13 · ADR-0006, 0008, 0009, 0010, 0011 · **Reviewed by:** `security`

**Why one place (invariant 3).** PRD §10.1 requires a log of every viewing of bride data. Postgres
has no `AFTER SELECT`, so no trigger can write it; the log exists only where reads are issued, and
is *complete* only because reads are issued here. A direct browser-to-Supabase query would be an
unlogged read. (ADR-0009 records where that guarantee stops: a JWT used outside this codebase.)

## How the door is built

`context.ts` is the **only** importer of the user-JWT client (`lib/supabase/user.ts`, lint-enforced).
It exports `defineRead` and `defineMutation` — never the client factory, never a context
constructor — so the only way to obtain a client is to be the body of one of those, and the wrapper
writes the access log before the result is returned. Data functions are defined in `lib/data/`
only: importing `defineRead`/`defineMutation` elsewhere is a lint error.

Each definition declares its **subjects**:

| `subjects` | Meaning | Log |
|---|---|---|
| `"per-bride"` | the body calls `ctx.subject(brideId)` for every bride it disclosed or changed | one `access_log` row per bride, sharing the call's request id; the wrapper throws if data came back and nobody was subjected |
| `"none"` | touches no bride data. The context has **no client**: only `ctx.rpc`, restricted at runtime to `NO_SUBJECT_RPCS` (`bootstrap_instructor` and the curriculum functions of migration 0008), and `ctx.subject` is a type error | none — the log records access to brides |
| `"database"` | may call only the self-logging RPCs (`today_screen`, `read_session_records`); the context has **no client** | written in-database, in the same statement as the read |

`brand.test.ts` imports every module here and fails on any exported function that is not a
`defineRead`/`defineMutation`, and pins what each one declares. It catches "declared per-bride,
subjected nobody"; it does not catch "subjected three of the five brides returned" — the
per-module tests do.

`logAccess` (`audit.ts`) has no free-text slot: closed action/resource unions, uuids only. When
#53's access-log migration revokes `INSERT on access_log` from `authenticated`, its one insert becomes
`rpc("log_access", …)`.

The actor is a source literal in the resolver. `requireInstructorContext` **refuses** any session
carrying `impersonated_by` (SDD §16.2); a support resolver exists, requiring that claim plus
`support_grant_id`, and nothing in Phase 1 uses it yet.

Failures carry no reason (`{ ok: false }`), and database errors carry the SQLSTATE only — a
Postgres message can quote the row that failed. Credentials travel as `Secret<T>` (`secret.ts`).

## Modules — the public API

| Module | Exports | Logged as |
|---|---|---|
| `brides.ts` | `listBrides(filter?)`, `getBrideCard(id)`, `createBride(input)` | `bride`; `bride_card` + `session_record` (same request id) |
| `courses.ts` | `createCourse(input)` (snapshot), `recomputeSchedule(courseId, options)` (proposal, writes nothing), `confirmSchedule(input)` (migration 0011; returns `brideStatus`, `cancelled` meaning confirmed but she is still cancelled), `completeCourse(id, { acknowledgedOutstanding })`, `reopenCourse(id)` (migration 0009) | `course`; `schedule` |
| `payments.ts` | `recordPayment(input)`, `getFinances()`, `getCoursePayments(courseId)` — the debt is defined once, in `internal/balance.ts`, and matches `today_screen` | `payment` |
| `sessions.ts` | `markDone(id)`, `cancel(id)`, `reschedule(id, target)` | `session` |
| `records.ts` | `readSessionRecords(ids)`, `upsertSessionRecord(input)` — private data, ADR-0009 | `session_record` (reads in-database) |
| `today.ts` | `getTodayScreen()` — one RPC; risk via `assessRisk()`, ADR-0008 | `today_screen` (in-database) |
| `instructor.ts` | `bootstrapInstructor(input)` — the signup transaction, migration 0002 | none (no bride exists) |
| `curricula.ts` | `listCurricula(options?)`, `getCurriculum(id)`, `createCurriculum(input)`, `duplicateCurriculum(input)`, `archiveCurriculum(id)`, `addTopic(input)`, `updateTopic(input)`, `reorderTopics(input)` — templates, one RPC each, migration 0008 | none (a template names no bride) |
| `context.ts` | `defineRead`, `defineMutation`, `requestPhoneOtp`, `verifyPhoneOtp`, `signOut`, error classes | — |
| `audit.ts` | `logAccess` — called by the wrappers only | — |
| `secret.ts` | `Secret<T>`, `secret()` | — |

`internal/` holds pure helpers (ids, phone → E.164, row parsers, the Jerusalem clock, the snapshot
schema) and the shared records reader; `testing/` holds the test double. Neither can obtain a client.

Rules every module follows: queries carry `tenant_id = ctx.tenantId` as well as being held to it by
RLS; columns are named, never `*`; money is selected `::text` and travels as a decimal string with
its currency, and is added or subtracted only in `internal/balance.ts`, on `bigint` hundredths; phone numbers are E.164 on write; **no insert takes an id from input** — ids are
generated by the database or server-side, because inserting another tenant's existing id returns
`23505` and confirms it exists.

Runtime backstops behind the types and the lint, because both can be cast or walked around
(#60 review): `subjects: "none"` is accepted only for the resources in `NO_SUBJECT_RESOURCES`
(`instructor`, `curriculum`), checked when the function is defined; `ctx.loggedRpc` accepts only
`today_screen` and `read_session_records`; and the instructor resolver refuses `impersonated_by`
at the top level of the claims *or* inside `app_metadata` / `user_metadata`. Test doubles in
`testing/` (and `lib/supabase/testing/`) are importable from `*.test.ts` only — lint, by resolved
path.

The session cookie lives 30 days (`lib/supabase/user.ts`). The matching **Auth inactivity
timeout** is a Supabase project setting and belongs to `infra` (#39); until it is set, a refresh
token outlives the cookie only on a device that still holds the cookie.

## Residual risk — non-atomic mutations

These mutations take more than one PostgREST call, so they are not one transaction:

| Function | Calls | What a failure between them can leave |
|---|---|---|
| `courses.confirmSchedule` | the RPC (sessions, course and bride together, atomic), then the log row | the schedule confirmed and its `update` row missing; a retry creates nothing, changes no status and writes the row |
| `sessions.reschedule` | find replacement, insert/update it, retire the original, then the log row | a replacement beside a still-`planned` original (inflates `sessions_remaining` — the safe direction for risk); or written and unlogged |
| `records.upsertSessionRecord` | ownership lookup, the RPC, then the log row | the note written and its `update` row missing |
| `courses.completeCourse`, `courses.reopenCourse` | the RPC (course and bride together, atomic), then the log row | the state changed and its `update` row missing; a retry leaves the course as it is and writes the row |

All of the above converge on retry (they find what the earlier attempt wrote), and in every case the
*data* is the caller's own, under RLS. What can be lost is the application-written log row for a
**write** — never for a read: reads either write their rows in-database in the same statement
(`today_screen`, `read_session_records`) or are not returned until the row is written. Making these
atomic needs RPCs from `database` (one function per mutation, writing its log row in the same
statement, as the readers do).

`payments.recordPayment` writes the row and then the log row, and does **not** converge: a retry
after a failed log write, or a double tap, records a second payment, which understates what she is
owed. There is no idempotency key, and an id from input is ruled out above. Until there is an RPC,
the form has to disable its button while pending, and must not retry on its own.

## The portal — not here yet

`portal.ts` arrives with **#53** (its `portal_database_login` migration: the `portal_reader` Postgres login, reached
through Supavisor via `PORTAL_DATABASE_URL`) and **#54** (the `/p#<token>` fragment link and the
form-POST exchange to `/p/session`). Per ADR-0010 and ADR-0011:

* There is **no service-role client** on the portal path, or anywhere deployed.
  `SUPABASE_SERVICE_ROLE_KEY` under `app/`, `lib/` or `components/` is a lint error.
* `portal.ts` reads `PORTAL_DATABASE_URL` — the only module that may — and calls only the
  `portal_*` functions, which look up by token hash and write their own `('bride_portal', …)`
  `access_log` rows. It does **not** call `logAccess`.
* `app/(portal)/` may not import the instructor modules (or `context.ts`), and instructor code may
  not import `portal.ts`. Both directions are enforced in `eslint.config.mjs`, and `portal.ts` has
  its own lint block forbidding any Supabase client.
