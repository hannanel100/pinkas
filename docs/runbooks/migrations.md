# Runbook — applying migrations

How a migration reaches a live Supabase project, who runs it, and why the path
is shaped this way. `infra` owns this mechanism; what is *inside* a migration
is `database`'s surface and is reviewed as such (CLAUDE.md, agents table).

## The decision: a named human applies migrations, not CI

`pnpm exec supabase db push`, run by hand from a linked local checkout of
`main`, by the project owner (currently: hannanel). CI holds no database
credential.

Why manual, when manual application is exactly how environments drift:

* **The credential that applies migrations can rewrite the RLS policies.** In
  this repo the schema *is* the isolation boundary (invariants 1, 2, 5). A CI
  secret that can push schema is not "CI can deploy" — it means anything that
  can read CI secrets or alter CI config can silently remove tenant isolation.
  CI logs and build artefacts are also precisely the places issue #27 forbids
  keys from reaching.
* **Cadence is low and the team is one person.** The drift that manual
  application risks is bounded by making verification a script instead of an
  eye: `scripts/verify-live-schema.sh` fails loudly when the linked project
  differs from `supabase/migrations/`.

Revisit when release cadence makes a forgotten push the larger risk. That
reversal is an ADR, not a quiet workflow edit.

## The rule that orders every schema release

**The app rolls back; the database mostly does not.** A bad deploy is reverted
in a minute; a migration that dropped a column is not. Therefore:

1. **Expand** — schema changes ship *ahead of* the code that needs them, and
   must be backward-compatible with the code currently in production (add
   columns nullable or defaulted, add new tables/views, never repurpose).
2. **Migrate** — deploy the code that uses the new shape.
3. **Contract** — drops and renames ship in a *later* release, once no deployed
   code path touches the old shape.

Never ship a migration and the code that depends on it as one atomic hope.

## Naming a new migration

```
supabase/migrations/NNNN_lower_snake_name.sql
```

* `NNNN` — four digits, zero-padded. **No gaps, no duplicates**: the numbers
  run 0001, 0002, 0003 … in an unbroken sequence.
* `lower_snake_name` — lowercase letters, digits and underscores only
  (`[a-z0-9_]+`), describing the change: `0003_revoke_default_anon_grants.sql`.
* Nothing else lives in `supabase/migrations/` — no READMEs, no
  subdirectories, no other extensions.

`scripts/test-schema.sh` (`qa`'s) enforces exactly this and applies the files in
numeric order; a name that does not match fails the run rather than being
applied out of order or skipped. This section and that script must say the
same thing. Changing one without the other is a bug.

### Picking the next number

1. Rebase onto `origin/main` first.
2. The next number is the highest `NNNN` in `supabase/migrations/` on `main`,
   plus one.
3. If two open branches pick the same number — routine with parallel work —
   the harness fails with "used more than once" wherever both files meet: on
   the second PR once it is rebased, or, if its checks were green before the
   first one merged, on `main` right after it merges. **The branch that merges
   second renumbers**: rebase, `git mv` its file to the next free number,
   re-run `pnpm test:schema`, push. If the duplicate already reached `main`,
   renumber there in a follow-up PR **before** anyone runs `db push`.

Renumbering is free *only because* of the rule in Procedure step 1: nothing is
applied to staging or production until it is merged to `main`. A migration
file's name is final at merge, never before. If a branch's migration was ever
pushed to a live project before merge, do not rename it — stop and ask, because
the project's migration ledger already records the old version and
`verify-live-schema.sh` will report the mismatch.

### When `supabase migration new` disagrees

`pnpm exec supabase migration new <name>` generates a **14-digit UTC
timestamp** prefix (`20260907065453_add_thing.sql`). The harness rejects it.
Either create the file by hand with the right name, or rename what the CLI
produced:

```bash
git mv supabase/migrations/20260907065453_add_thing.sql \
       supabase/migrations/0003_add_thing.sql
```

The Supabase CLI itself is indifferent: it accepts any all-digit version
prefix, so `db push` orders and records `0003` correctly, and the four-digit
names sort before any timestamp-named file should one ever appear.

### Why four digits and not timestamps

Timestamps have a real argument: they never collide across concurrent
branches. The four-digit form was kept deliberately, not by inertia (#45):

* **A gap is detectable; a missing timestamp is not.** With a dense sequence,
  the harness proves the checkout holds *every* migration. With timestamps, a
  file lost in a merge just isn't there, and the suite reports green on a
  schema no environment has.
* **Collisions are cheap here.** They fail loudly in CI and are fixed by one
  `git mv` on an unmerged branch, because unmerged migrations are never
  applied anywhere (above).
* **`0001_init.sql` cannot be renamed** — it is applied to staging and must
  stay byte-identical to `docs/schema.sql`. Moving to timestamps would mean
  two naming forms coexisting forever.

Revisit if collisions become a weekly cost rather than an occasional one.
Switching is an ADR, and the harness's ordering and gap checks change in the
same PR as this section.

## Procedure

Prerequisites, once per machine:

```bash
pnpm install                      # brings the pinned Supabase CLI (devDependency)
pnpm exec supabase login          # opens the browser; token lands in your keychain
pnpm exec supabase init           # only if supabase/config.toml does not exist yet
```

Per migration:

1. **Preconditions.** The migration is merged to `main`; CI is green, including
   the `schema.test.sql` suite against the bootstrap harness. Migration files
   live in `supabase/migrations/` and are never edited or deleted once applied
   anywhere. `0001_init.sql` specifically must remain byte-identical to
   `docs/schema.sql` — see "What `docs/schema.sql` means" below.
2. **Staging first.**
   ```bash
   pnpm exec supabase link --project-ref <staging-ref>   # prompts for db password
   pnpm exec supabase db push                            # lists pending; confirm
   ./scripts/verify-live-schema.sh
   ```
   If the migration touches tables, policies, views or grants, also run the
   live RLS harness (staging only — it seeds and deletes data):
   ```bash
   PINKAS_LIVE_TEST=staging node scripts/test-live-rls.mjs
   ```
   The harness seeds through each throwaway tenant's own JWT and uses the
   service key only for `auth.admin` (creating and deleting the two users):
   since `portal_database_login` the service key holds nothing in `public`. It deletes
   everything it seeded **except its `access_log` rows** — nobody can delete
   from the audit log, by design. It prints the throwaway tenant ids and the
   run's `request_id` so those rows can be recognised. Staging holds fake
   data only.

   `verify-live-schema.sh` step 4 needs two connection strings, exported for
   one shell session from the operator's keychain and never written to a
   file: `LIVE_DB_URL` (the migration role, `postgres`; the step runs
   read-only) and `LIVE_PORTAL_DB_URL` (the `portal_reader` login set up by
   the infra runbook). Both must have the form
   `postgresql://<user>:<password>@<host>[:<port>]/<database>[?sslmode=...]`
   with the password percent-encoded; the script refuses anything else without
   printing it. Without them the script exits 2 — partially verified.

   Step 4's NOTE lines are for a human to read: they name grants that come from
   the platform or `PUBLIC`, and every role that is a member of the migration
   role (the Supabase CLI's `cli_login_*` logins are expected there).

   **Before pushing `portal_database_login`**, run as the migration role (the header of `portal_database_login`
   explains each):
   ```sql
   select rolname from pg_roles where rolname in ('portal_owner', 'portal_reader');  -- expect 0 rows
   select rolcreaterole from pg_roles where rolname = current_user;                 -- expect t
   select has_schema_privilege(current_user, 'public', 'CREATE WITH GRANT OPTION'); -- expect t
   ```
   If the first returns a row — for example a throwaway login left from #56's
   Supavisor check — drop that role first. `portal_database_login` refuses a pre-existing role
   that has a login, a member, a grant or settings of its own.

   **Before pushing `0006`** (and any migration that creates a role or hands
   an object to one), run as the migration role and confirm one row, `t`:
   ```sql
   select admin_option from pg_auth_members
    where roleid = 'authenticated'::regrole and member = 'postgres'::regrole;
   ```
   No row, or `f`, means `0006` will fail on that project — atomically,
   since the file is one transaction. Stop and take it back to `database`.
   CI can rehearse a non-superuser apply:
   `SCHEMA_TEST_AS_MIGRATOR=1 ./scripts/test-schema.sh` (throwaway cluster
   only — it creates a cluster-wide role).
3. **Production.**
   ```bash
   pnpm exec supabase link --project-ref <prod-ref>
   pnpm exec supabase db push
   ./scripts/verify-live-schema.sh
   ```
   Never run the seeding harness against production. The read-only anon check
   (`PINKAS_LIVE_TEST=prod-anon-only`) is safe there.
4. **Record.** Comment on the PR or ticket: migration name(s), project ref,
   date, and the tail of the verify output. Applied-by-whom should never be a
   matter of memory.

## What `docs/schema.sql` means (decided under #31)

**The frozen initial state.** `docs/schema.sql` is the authoritative Phase 1
schema document and is, byte for byte, `0001_init.sql`. It is not edited to
follow later migrations. The current schema is `0001` plus every later
migration in order — exactly what `scripts/test-schema.sh` builds for CI, and
what steps 2 and 3 of `scripts/verify-live-schema.sh` compare against the
live project. Step 1 of that script checks only the byte identity.

Why not a maintained "current state" document: applied migrations are
immutable and expand/contract means the deltas carry the reasoning; a
hand-maintained full copy would be a second description that can disagree
with the first, with nothing to say which is right. The executable statement
of current behaviour is `docs/schema.test.sql`.

## Grants: closed by default (decided under #31)

From `0005` on, objects a migration creates in `public` arrive with **no**
privileges for `anon`, `authenticated` or `PUBLIC`; from `portal_database_login`
([ADR-0010](../adr/0010-portal-database-login.md)) none for `service_role`
either. Every migration grants explicitly, next to the `CREATE`, exactly what
its access path needs, and to no one else:

* `authenticated` — instructor traffic.
* `portal_reader` — the bride portal's database login. It holds `EXECUTE` on
  the `portal_*` functions and nothing else; a new portal capability is a new
  `portal_*` function owned by `portal_owner`, never a table or view grant.
* `portal_owner` — owner of those functions (`NOLOGIN`, `NOBYPASSRLS`); it gets
  the column grants and the `to portal_owner` policies the functions need.
* **Never** `anon`, and **never** `service_role`. Nothing deployed uses the
  service-role key (ADR-0010 §3), and a grant to it is a grant to a
  `BYPASSRLS` role.

The platform's default privileges would grant `EXECUTE` on every new function
to `anon`, `authenticated` and `service_role`; `0005` removed those defaults
for `anon`, `authenticated` and `PUBLIC`, and `portal_database_login` (#53) for `service_role`, so a
new function is executable by its owner alone until a migration grants it.
Grant explicitly; a defensive `revoke` next to the grant is welcome but no
longer load-bearing. Every `SECURITY DEFINER` function sets
`search_path = pg_catalog, pg_temp` and schema-qualifies its types and
relations — never `search_path = ''`, which still searches `pg_temp` first
for type and relation names (security review of #61). The
`#31` and `#53` sections of `schema.test.sql` enumerate every object in
`public` for every one of these roles, so a migration that breaks this fails
CI; `verify-live-schema.sh` step 4 asserts the same on the live project.

## The platform-object allowlist (decided under #31)

A hosted project injects objects into `public` that no migration creates —
today `public.rls_auto_enable()`, Supabase's auto-RLS event-trigger function.
`verify-live-schema.sh` step 3 absorbs those, and only those. A diff
statement is absorbed only when the *whole statement* has an expected exact
shape: single-line statements against anchored patterns (`PLATFORM_EXACT`),
statements with a body by SHA-256 of their full text (`PLATFORM_PINNED`). A
changed body, another overload, an `ALTER ... OWNER TO`, or a grant on any of
our objects is drift. Grants on our objects are never allowlisted — `0005`
states them all.

A clean run requires the CLI's own "No schema changes found" marker; empty
output without it fails, because it cannot be told from a broken run.

**First run after #31 — pinning.** `PLATFORM_PINNED` ships empty, because the
live `CREATE` statement for `rls_auto_enable()` has not been captured yet.
The first step-3 run therefore fails, printing that statement labelled
*unpinned platform candidate* with its hash. Compare it with Supabase's
published definition; if it matches, add the hash to `PLATFORM_PINNED` in a
reviewed commit and re-run. A later platform change to the function shows up
the same way and is re-pinned the same way.

Adding or pinning an entry is a reviewed change, not a way to get a green
run: name the object, say where it comes from, and confirm it is owned by a
platform role. The filter can be exercised without a project:

```bash
bash scripts/verify-live-schema.sh --filter-diff < captured-diff.sql
```

## Rollback

* **Bad code, good schema** — Instant Rollback ([vercel.md](./vercel.md#rollback)). This is
  the normal case the expand/contract rule exists to preserve.
* **Bad migration, nothing depends on it yet** — write a new forward migration
  that undoes it. Applied migration files are never edited or removed.
* **Destructive mistake** — Supabase PITR (SDD §16.1, backups). Last resort:
  it restores the whole database, losing writes since the restore point. The
  §16.1 restore drill is what makes this a plan rather than a hope.

## Rotating the `portal_reader` password

Any role can change its own password and its own defaults, so whoever held a
leaked `PORTAL_DATABASE_URL` may have left settings behind that survive a new
password (ADR-0010, consequences). Rotate with all of this, as the migration
role, in one `psql` session. The portal is down between the first and last
statement.

```sql
alter role portal_reader nologin;
select pg_terminate_backend(pid) from pg_stat_activity where usename = 'portal_reader';
alter role portal_reader reset all;
alter role portal_reader in database postgres reset all;  -- "reset all" alone does not reach these
alter role portal_reader connection limit 20;             -- restore what portal_database_login sets
alter role portal_reader set statement_timeout = '2s';
\password portal_reader
alter role portal_reader login;
```

`\password` prompts, and sends only a hash, so the password reaches neither the
shell history nor the server log. Then update `PORTAL_DATABASE_URL` where it is
stored and run `./scripts/verify-live-schema.sh`: step 4 fails if any other
setting is left on either portal role. If a later migration sets something else
on `portal_reader`, add it here and to that check.

## Credentials

* `SUPABASE_ACCESS_TOKEN` — created by `supabase login`, held in the
  operator's OS keychain (or exported for one shell session). Never in the
  repo, never in `.env*`, never in Vercel, never in CI.
* **Database passwords** — password manager only; entered interactively at
  `link` time.
* Nothing in this runbook needs the service-role key. If a step seems to,
  the step is wrong.
