-- =============================================================
-- Verification: tenant isolation, portal surface, risk tiers
-- Any failure raises and aborts (psql -v ON_ERROR_STOP=1).
-- =============================================================
\set A '''a0000000-0000-4000-8000-000000000001'''
\set B '''b0000000-0000-4000-8000-000000000002'''

-- ---------- seed as superuser (bypasses RLS) ----------
insert into instructor (id, full_name, phone) values
  (:A, 'Michal (tenant A)', '050-0000001'),
  (:B, 'Sara  (tenant B)',  '050-0000002');

insert into bride (id, tenant_id, first_name, wedding_date, status) values
  ('a1000000-0000-4000-8000-000000000001', :A, 'Noa',   current_date + 34, 'active'),
  ('b1000000-0000-4000-8000-000000000001', :B, 'Rivka', current_date + 60, 'active');

insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, status) values
  ('a2000000-0000-4000-8000-000000000001', :A, 'a1000000-0000-4000-8000-000000000001', '{"topics":[]}', current_date + 20, 'active'),
  ('b2000000-0000-4000-8000-000000000001', :B, 'b1000000-0000-4000-8000-000000000001', '{"topics":[]}', current_date + 46, 'active');

insert into session (id, tenant_id, course_id, order_index, scheduled_at, location, status) values
  ('a3000000-0000-4000-8000-000000000001', :A, 'a2000000-0000-4000-8000-000000000001', 1, now() + interval '1 day', 'Herzl 14', 'planned'),
  ('b3000000-0000-4000-8000-000000000001', :B, 'b2000000-0000-4000-8000-000000000001', 1, now() + interval '2 day', 'Weizmann 3', 'planned');

insert into session_record (session_id, tenant_id, private_note, needs_review_note) values
  ('a3000000-0000-4000-8000-000000000001', :A, 'A private note', 'A review note'),
  ('b3000000-0000-4000-8000-000000000001', :B, 'B private note', 'B review note');

insert into payment (id, tenant_id, course_id, amount, method, paid_at) values
  ('a4000000-0000-4000-8000-000000000001', :A, 'a2000000-0000-4000-8000-000000000001', 100, 'bit',  current_date),
  ('b4000000-0000-4000-8000-000000000001', :B, 'b2000000-0000-4000-8000-000000000001', 200, 'cash', current_date);

-- risk-tier fixtures, all under tenant A
insert into bride (id, tenant_id, first_name, wedding_date, status) values
  ('a1000000-0000-4000-8000-0000000000c1', :A, 'Crit',   current_date + 28,  'active'),
  ('a1000000-0000-4000-8000-0000000000d1', :A, 'High',   current_date + 214, 'active'),
  ('a1000000-0000-4000-8000-0000000000e1', :A, 'Med',    current_date + 214, 'active'),
  ('a1000000-0000-4000-8000-0000000000f1', :A, 'Info',   current_date + 20,  'active'),
  ('a1000000-0000-4000-8000-00000000000b', :A, 'None',   current_date + 214, 'active');

insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, status) values
  ('a2000000-0000-4000-8000-0000000000c1', :A, 'a1000000-0000-4000-8000-0000000000c1', '{}', current_date + 14,  'active'),
  ('a2000000-0000-4000-8000-0000000000d1', :A, 'a1000000-0000-4000-8000-0000000000d1', '{}', current_date + 200, 'active'),
  ('a2000000-0000-4000-8000-0000000000e1', :A, 'a1000000-0000-4000-8000-0000000000e1', '{}', current_date + 200, 'active'),
  ('a2000000-0000-4000-8000-0000000000f1', :A, 'a1000000-0000-4000-8000-0000000000f1', '{}', current_date + 6,   'active'),
  ('a2000000-0000-4000-8000-00000000000b', :A, 'a1000000-0000-4000-8000-00000000000b', '{}', current_date + 200, 'active');

-- critical: 5 sessions left, only 2 whole weeks to the deadline
insert into session (tenant_id, course_id, order_index, scheduled_at, status)
select :A, 'a2000000-0000-4000-8000-0000000000c1', g, now() + (g || ' day')::interval, 'planned'
from generate_series(1,5) g;

-- high: a cancellation older than 7 days that was never rescheduled
insert into session (tenant_id, course_id, order_index, scheduled_at, status) values
  (:A, 'a2000000-0000-4000-8000-0000000000d1', 1, now() - interval '10 days', 'cancelled'),
  (:A, 'a2000000-0000-4000-8000-0000000000d1', 2, now() + interval '3 days',  'planned');

-- medium: last completed session was more than 21 days ago
insert into session (tenant_id, course_id, order_index, scheduled_at, status) values
  (:A, 'a2000000-0000-4000-8000-0000000000e1', 1, now() - interval '30 days', 'done'),
  (:A, 'a2000000-0000-4000-8000-0000000000e1', 2, now() + interval '3 days',  'planned');

-- info: nothing outstanding, but the wedding is inside 30 days
insert into session (tenant_id, course_id, order_index, scheduled_at, status) values
  (:A, 'a2000000-0000-4000-8000-0000000000f1', 1, now() - interval '2 days', 'done');

-- none: healthy course
insert into session (tenant_id, course_id, order_index, scheduled_at, status) values
  (:A, 'a2000000-0000-4000-8000-00000000000b', 1, now() - interval '2 days', 'done'),
  (:A, 'a2000000-0000-4000-8000-00000000000b', 2, now() + interval '3 days', 'planned');

-- =============================================================
-- Switch to an ordinary authenticated user acting as tenant A
-- =============================================================
set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';

do $$
declare n int; txt text;
begin
  -- auth.uid() resolves
  if auth.uid() is null then
    raise exception 'FAIL: auth.uid() did not resolve from the JWT claim';
  end if;

  -- 1. tenant A sees only its own brides
  select count(*) into n from bride;
  if n <> 6 then raise exception 'FAIL: tenant A sees % brides, expected 6 (its own)', n; end if;

  -- 2. tenant B's bride is invisible even when addressed by primary key
  select count(*) into n from bride where id = 'b1000000-0000-4000-8000-000000000001';
  if n <> 0 then raise exception 'FAIL: tenant A read tenant B bride by id'; end if;

  -- 3. private records are isolated
  select count(*) into n from session_record;
  if n <> 1 then raise exception 'FAIL: tenant A sees % session_records, expected 1', n; end if;

  -- #34: the private columns are no longer directly readable at all; that
  -- private_note never crosses tenants is asserted through the audited
  -- reader in the "#31 / #34" section below.
  begin
    select count(*) into n from session_record where private_note like 'B %';
    raise exception 'FAIL: authenticated can read session_record.private_note directly';
  exception when insufficient_privilege then null;
  end;

  -- 4. views respect the caller's RLS (this is what security_invoker buys)
  select count(*) into n from v_course_risk;
  if n <> 6 then raise exception 'FAIL: v_course_risk leaked across tenants (% rows)', n; end if;

  -- #53 (portal_database_login): portal_session_view has no direct reader but portal_owner;
  -- an instructor JWT is refused outright. That it still respects the
  -- caller's RLS (security_invoker) is asserted in the #53 section under a
  -- temporary, rolled-back grant.
  begin
    select count(*) into n from portal_session_view where bride_id = 'b1000000-0000-4000-8000-000000000001';
    raise exception 'FAIL: authenticated can read portal_session_view (% rows)', n;
  exception when insufficient_privilege then null;
  end;

  -- 5. writes cannot be attributed to another tenant
  begin
    insert into bride (tenant_id, first_name) values ('b0000000-0000-4000-8000-000000000002', 'Injected');
    raise exception 'FAIL: WITH CHECK allowed an insert under a foreign tenant_id';
  exception when insufficient_privilege then null;
  end;

  -- 6. updates to another tenant's row affect nothing
  update bride set first_name = 'Hacked' where id = 'b1000000-0000-4000-8000-000000000001';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: updated % of tenant B rows', n; end if;

  -- 6b. payments (#12): another tenant's are invisible by primary key, cannot
  -- be changed, and cannot be written in her name
  select count(*) into n from payment where id = 'b4000000-0000-4000-8000-000000000001';
  if n <> 0 then raise exception 'FAIL: tenant A read a tenant B payment by id'; end if;
  select count(*) into n from payment where id = 'a4000000-0000-4000-8000-000000000001';
  if n <> 1 then raise exception 'FAIL: tenant A cannot read its own payment'; end if;
  update payment set amount = 1 where id = 'b4000000-0000-4000-8000-000000000001';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: updated % of tenant B payments', n; end if;
  delete from payment where id = 'b4000000-0000-4000-8000-000000000001';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'FAIL: deleted % of tenant B payments', n; end if;
  begin
    insert into payment (tenant_id, course_id, amount, method, paid_at) values
      ('b0000000-0000-4000-8000-000000000002', 'b2000000-0000-4000-8000-000000000001', 1, 'cash', current_date);
    raise exception 'FAIL: WITH CHECK allowed a payment under a foreign tenant_id';
  exception when insufficient_privilege then null;
  end;

  -- 7. access_log is append-only for instructors
  insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource)
    values (auth.uid(), 'instructor', auth.uid(),
            'a1000000-0000-4000-8000-000000000001', 'read', 'bride');
  begin
    delete from access_log;
    raise exception 'FAIL: access_log rows were deletable';
  exception when insufficient_privilege then null;
  end;

  raise notice 'PASS: tenant isolation, view invocation, write-side checks, append-only log';
end $$;

-- =============================================================
-- Portal surface: the column list is the contract (ADR-0003)
-- =============================================================
do $$
declare cols text; n int;
begin
  select string_agg(column_name, ',' order by ordinal_position) into cols
  from information_schema.columns
  where table_schema = 'public' and table_name = 'portal_session_view';

  if cols <> 'id,bride_id,order_index,scheduled_at,duration_minutes,location,status' then
    raise exception 'FAIL: portal_session_view surface changed -> %', cols;
  end if;

  -- the three private fields must exist in exactly one relation: session_record
  select count(distinct table_name) into n
  from information_schema.columns
  where table_schema = 'public'
    and column_name in ('private_note','needs_review_note','covered_topic_ids');
  if n <> 1 then
    raise exception 'FAIL: private fields are exposed by % relations, expected 1', n;
  end if;

  raise notice 'PASS: portal exposes exactly 7 non-private columns; private fields confined to session_record';
end $$;

-- =============================================================
-- Risk tiers (§9)
-- =============================================================
do $$
declare r record; got text;
begin
  for r in
    select * from (values
      ('a2000000-0000-4000-8000-0000000000c1','critical','wont_finish_in_time'),
      ('a2000000-0000-4000-8000-0000000000d1','high','cancelled_not_rescheduled'),
      ('a2000000-0000-4000-8000-0000000000e1','medium','no_recent_session'),
      ('a2000000-0000-4000-8000-0000000000f1','info','wedding_approaching'),
      ('a2000000-0000-4000-8000-00000000000b','none',null)
    ) as t(course_id, want_level, want_reason)
  loop
    select risk_level::text || '/' || coalesce(risk_reason_code,'-') into got
    from v_course_risk where course_id = r.course_id::uuid;

    if got is distinct from (r.want_level || '/' || coalesce(r.want_reason,'-')) then
      raise exception 'FAIL: course % ranked %, expected %/%',
        r.course_id, got, r.want_level, coalesce(r.want_reason,'-');
    end if;
  end loop;
  raise notice 'PASS: all five risk tiers rank as specified in §9';
end $$;

reset role;

-- =============================================================
-- BEGIN #36 — bootstrap_instructor: the signup seed is atomic
-- Requires migration 0002_bootstrap_instructor_atomic.sql.
-- =============================================================
-- Tenants used below: C = c0000000-0000-4000-8000-000000000003 (clean signup),
-- D = d0000000-0000-4000-8000-000000000004 (signup that fails partway).
-- Written out literally rather than as psql variables: psql does not
-- interpolate :vars inside the dollar-quoted DO blocks that follow.

-- Carries ids between role switches so the cross-tenant check below can
-- address a seeded row by primary key, not only by tenant_id.
create temp table bootstrap36 (label text primary key, id uuid);
grant all on bootstrap36 to authenticated;

-- ---------- shape: the properties that make it safe, not just correct ----------
do $$
declare f pg_proc%rowtype;
begin
  select * into f from pg_proc
  where oid = to_regprocedure('public.bootstrap_instructor(text,text,jsonb,text,jsonb)');
  if f.oid is null then
    raise exception 'FAIL: bootstrap_instructor(text,text,jsonb,text,jsonb) is missing';
  end if;

  -- security definer would bypass RLS for every row the seed writes, turning
  -- the signup helper into a tenant-forgery primitive (invariant 1).
  if f.prosecdef then
    raise exception 'FAIL: bootstrap_instructor is SECURITY DEFINER';
  end if;

  -- a procedure can COMMIT mid-body; that is precisely the partial state
  -- this ticket exists to make impossible.
  if f.prokind <> 'f' then
    raise exception 'FAIL: bootstrap_instructor is not a plain function (prokind=%)', f.prokind;
  end if;

  if f.proconfig is null
     or not exists (select 1 from unnest(f.proconfig) c where c like 'search_path=%') then
    raise exception 'FAIL: bootstrap_instructor does not pin search_path';
  end if;

  -- no instructor-id parameter: the tenant can only ever be auth.uid()
  if exists (select 1 from unnest(f.proargnames) a
             where a in ('p_id','p_instructor_id','p_tenant_id')) then
    raise exception 'FAIL: bootstrap_instructor takes a caller-supplied tenant id';
  end if;

  if not has_function_privilege('authenticated', f.oid, 'execute') then
    raise exception 'FAIL: authenticated cannot execute bootstrap_instructor';
  end if;
  if has_function_privilege('service_role', f.oid, 'execute') then
    raise exception 'FAIL: service_role can execute bootstrap_instructor (invariant 5)';
  end if;
  if has_function_privilege('anon', f.oid, 'execute') then
    raise exception 'FAIL: anon can execute bootstrap_instructor';
  end if;
  if exists (select 1 from aclexplode(f.proacl) a where a.grantee = 0) then
    raise exception 'FAIL: bootstrap_instructor is executable by PUBLIC';
  end if;

  raise notice 'PASS: bootstrap_instructor is invoker-rights, a function, search_path-pinned, granted only to authenticated';
end $$;

-- ---------- happy path, as a brand-new tenant C ----------
set role authenticated;
set request.jwt.claims = '{"sub":"c0000000-0000-4000-8000-000000000003"}';

do $$
declare r record; n int; ord text;
begin
  select * into r from public.bootstrap_instructor(
    'Chana (tenant C)',
    '+972500000003',
    '[{"name":"reminder","body":"hi {{bride_name}} - {{date}} {{time}} {{location}}"},
      {"name":"welcome","body":"welcome {{bride_name}} - {{instructor_name}}"}]'::jsonb,
    'chana@example.test',
    '{"name":"C starter","description":"seeded template",
      "topics":[{"title":"Topic one","estimated_minutes":60},{"title":"Topic two"}]}'::jsonb);

  if r.instructor_id <> 'c0000000-0000-4000-8000-000000000003' then
    raise exception 'FAIL: bootstrap returned instructor_id %, expected auth.uid()', r.instructor_id;
  end if;
  if not r.was_created then raise exception 'FAIL: was_created false on first bootstrap'; end if;
  if r.seeded_template_count <> 2 then
    raise exception 'FAIL: seeded % templates, expected 2', r.seeded_template_count;
  end if;
  if r.seeded_curriculum_id is null then raise exception 'FAIL: no curriculum seeded'; end if;

  insert into bootstrap36 values ('curriculum', r.seeded_curriculum_id);

  -- every seeded row is tenant-scoped from the moment it exists (invariant 1)
  select count(*) into n from instructor where id = auth.uid();
  if n <> 1 then raise exception 'FAIL: instructor row not visible to its own tenant'; end if;

  select count(*) into n from message_template where tenant_id = auth.uid() and is_system;
  if n <> 2 then raise exception 'FAIL: % system templates for tenant C, expected 2', n; end if;

  select count(*) into n from message_template where tenant_id = auth.uid() and not is_system;
  if n <> 0 then raise exception 'FAIL: bootstrap seeded % non-system templates', n; end if;

  select count(*) into n from curriculum where tenant_id = auth.uid();
  if n <> 1 then raise exception 'FAIL: % curricula for tenant C, expected 1', n; end if;

  select count(*) into n from curriculum where id = r.seeded_curriculum_id and default_session_count = 2;
  if n <> 1 then raise exception 'FAIL: default_session_count was not derived from the topic count'; end if;

  select string_agg(order_index::text, ',' order by order_index) into ord
  from curriculum_topic where curriculum_id = r.seeded_curriculum_id and tenant_id = auth.uid();
  if ord is distinct from '1,2' then
    raise exception 'FAIL: seeded topic order_index list is %, expected 1,2', ord;
  end if;

  -- invariant 6: bootstrap seeds a *template*. A course (and its snapshot) is
  -- created later, from it — never here.
  select count(*) into n from course where tenant_id = auth.uid();
  if n <> 0 then raise exception 'FAIL: bootstrap created % course rows', n; end if;

  raise notice 'PASS: bootstrap seeds instructor + system templates + curriculum template, all tenant-scoped';
end $$;

-- ---------- a retry must not double-seed ----------
do $$
declare r record; n int;
begin
  select * into r from public.bootstrap_instructor(
    'Chana again', '+972500000003',
    '[{"name":"reminder","body":"second attempt"}]'::jsonb,
    null,
    '{"name":"C starter again","topics":[{"title":"Topic three"}]}'::jsonb);

  if r.was_created then raise exception 'FAIL: second bootstrap reported a fresh instructor'; end if;
  if r.seeded_template_count <> 0 then
    raise exception 'FAIL: second bootstrap seeded % more templates', r.seeded_template_count;
  end if;
  if r.seeded_curriculum_id is not null then
    raise exception 'FAIL: second bootstrap seeded another curriculum';
  end if;

  select count(*) into n from message_template where tenant_id = auth.uid();
  if n <> 2 then raise exception 'FAIL: tenant C now has % templates, expected 2', n; end if;
  select count(*) into n from curriculum where tenant_id = auth.uid();
  if n <> 1 then raise exception 'FAIL: tenant C now has % curricula, expected 1', n; end if;
  select count(*) into n from curriculum_topic where tenant_id = auth.uid();
  if n <> 2 then raise exception 'FAIL: tenant C now has % topics, expected 2', n; end if;
  select count(*) into n from instructor where full_name = 'Chana again';
  if n <> 0 then raise exception 'FAIL: second bootstrap overwrote the instructor row'; end if;

  raise notice 'PASS: bootstrap is idempotent - a retry seeds only what is missing';
end $$;

-- ---------- an unauthenticated caller gets nothing ----------
set request.jwt.claims = '{}';
do $$
begin
  perform * from public.bootstrap_instructor(
    'Nobody', '+972500000000', '[{"name":"x","body":"y"}]'::jsonb);
  raise exception 'FAIL: bootstrap ran without an authenticated caller';
exception when sqlstate '28000' then null;
end $$;

-- ---------- tenant A cannot see anything tenant C was seeded ----------
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
declare n int;
begin
  select count(*) into n from curriculum
   where id = (select id from bootstrap36 where label = 'curriculum');
  if n <> 0 then raise exception 'FAIL: tenant A read tenant C curriculum by primary key'; end if;

  select count(*) into n from curriculum
   where tenant_id = 'c0000000-0000-4000-8000-000000000003';
  if n <> 0 then raise exception 'FAIL: tenant A sees % of tenant C curricula', n; end if;

  select count(*) into n from curriculum_topic
   where curriculum_id = (select id from bootstrap36 where label = 'curriculum');
  if n <> 0 then raise exception 'FAIL: tenant A sees tenant C curriculum topics'; end if;

  select count(*) into n from message_template
   where tenant_id = 'c0000000-0000-4000-8000-000000000003';
  if n <> 0 then raise exception 'FAIL: tenant A sees tenant C message templates'; end if;

  select count(*) into n from instructor
   where id = 'c0000000-0000-4000-8000-000000000003';
  if n <> 0 then raise exception 'FAIL: tenant A read tenant C instructor row'; end if;

  raise notice 'PASS: the bootstrapped rows are invisible to another tenant, including by primary key';
end $$;

-- ---------- atomicity: a failure partway leaves nothing behind ----------
-- estimated_minutes = 0 trips curriculum_topic's CHECK on the *last* insert
-- the function performs, i.e. after the instructor row, the templates and the
-- curriculum row have all been written.
set request.jwt.claims = '{"sub":"d0000000-0000-4000-8000-000000000004"}';
do $$
begin
  perform * from public.bootstrap_instructor(
    'Dvora (tenant D)', '+972500000004',
    '[{"name":"reminder","body":"hi {{bride_name}}"},{"name":"welcome","body":"welcome"}]'::jsonb,
    null,
    '{"name":"D starter","topics":[{"title":"Fine"},{"title":"Broken","estimated_minutes":0}]}'::jsonb);
  raise exception 'FAIL: bootstrap accepted a topic violating estimated_minutes > 0';
exception when check_violation then null;
end $$;

-- Counted as superuser: RLS must not be the reason the rows look absent.
reset role;
do $$
declare n int;
begin
  select count(*) into n from instructor where id = 'd0000000-0000-4000-8000-000000000004';
  if n <> 0 then raise exception 'FAIL: a failed bootstrap left an instructor row behind'; end if;
  select count(*) into n from message_template where tenant_id = 'd0000000-0000-4000-8000-000000000004';
  if n <> 0 then raise exception 'FAIL: a failed bootstrap left % templates behind', n; end if;
  select count(*) into n from curriculum where tenant_id = 'd0000000-0000-4000-8000-000000000004';
  if n <> 0 then raise exception 'FAIL: a failed bootstrap left a curriculum behind'; end if;
  select count(*) into n from curriculum_topic where tenant_id = 'd0000000-0000-4000-8000-000000000004';
  if n <> 0 then raise exception 'FAIL: a failed bootstrap left curriculum topics behind'; end if;
end $$;

-- The same payload with the one bad value corrected must succeed. Without
-- this, the assertions above would also pass if the call had failed at the
-- very first statement and proved nothing about partial state.
set role authenticated;
set request.jwt.claims = '{"sub":"d0000000-0000-4000-8000-000000000004"}';
do $$
declare r record;
begin
  select * into r from public.bootstrap_instructor(
    'Dvora (tenant D)', '+972500000004',
    '[{"name":"reminder","body":"hi {{bride_name}}"},{"name":"welcome","body":"welcome"}]'::jsonb,
    null,
    '{"name":"D starter","topics":[{"title":"Fine"},{"title":"Fixed","estimated_minutes":45}]}'::jsonb);
  if not r.was_created then
    raise exception 'FAIL: the rolled-back bootstrap had left an instructor row after all';
  end if;
  if r.seeded_template_count <> 2 or r.seeded_curriculum_id is null then
    raise exception 'FAIL: the corrected payload did not seed the full account';
  end if;
end $$;

reset role;
do $$
declare n int;
begin
  select count(*) into n from curriculum_topic
   where tenant_id = 'd0000000-0000-4000-8000-000000000004';
  if n <> 2 then raise exception 'FAIL: tenant D has % topics after a clean bootstrap, expected 2', n; end if;
  raise notice 'PASS: a bootstrap that fails partway leaves no instructor, template, curriculum or topic behind';
end $$;

drop table bootstrap36;
-- =============================================================
-- END #36
-- =============================================================

-- =============================================================
-- BEGIN #38 + #42 — v_course_risk: the Asia/Jerusalem clock, and no tier
-- without a deadline
-- Requires migration 0003_risk_clock_and_null_deadline.sql.
-- =============================================================
-- Tenant E = 38000000-0000-4000-8000-0000000000e0. Its boundary fixtures use
-- FIXED dates in 2030 and call course_risk(p_today) directly, so every
-- boundary is pinned to a known civil date instead of depending on when the
-- suite runs. The view itself is then checked to be course_risk(<Israeli today>).
--
-- The Israeli-midnight instants used below:
--   2030-03-01 22:30Z = 2030-03-02 00:30 in Jerusalem (IST, UTC+2) — UTC date 03-01
--   2030-07-01 21:30Z = 2030-07-02 00:30 in Jerusalem (IDT, UTC+3) — UTC date 07-01
-- Every boundary fixture is chosen so that the UTC reading gives a DIFFERENT
-- answer: reverting to `current_date` / `now()` arithmetic fails this block.

reset role;
set timezone = 'UTC';   -- what a Supabase session runs under

insert into instructor (id, full_name, phone) values
  ('38000000-0000-4000-8000-0000000000e0', 'Esther (tenant E, #38/#42)', '050-0000038');

insert into bride (id, tenant_id, first_name, wedding_date, status) values
  -- #42: no deadline, no wedding date
  ('38100000-0000-4000-8000-000000000001', '38000000-0000-4000-8000-0000000000e0', 'NoDeadline',    null,                        'active'),
  -- #42: no deadline, wedding close — must fall through to `info`, not `critical`
  ('38100000-0000-4000-8000-000000000002', '38000000-0000-4000-8000-0000000000e0', 'NoDeadlineWed', date '2030-03-20',           'active'),
  -- #38: critical boundary at Israeli midnight
  ('38100000-0000-4000-8000-000000000003', '38000000-0000-4000-8000-0000000000e0', 'CritEdge',      date '2030-06-01',           'active'),
  -- #38: stale-cancellation boundary
  ('38100000-0000-4000-8000-000000000004', '38000000-0000-4000-8000-0000000000e0', 'StaleEdge',     date '2031-06-01',           'active'),
  -- #38: no-recent-session boundary
  ('38100000-0000-4000-8000-000000000005', '38000000-0000-4000-8000-0000000000e0', 'MedEdge',       date '2031-06-01',           'active'),
  -- #38: the live view, relative to the real Israeli today
  ('38100000-0000-4000-8000-000000000006', '38000000-0000-4000-8000-0000000000e0', 'LiveClock',     jerusalem_date(now()) + 200, 'active'),
  -- soft-deleted bride with an active course: must not rank at all
  ('38100000-0000-4000-8000-000000000007', '38000000-0000-4000-8000-0000000000e0', 'DeletedBride',  null,                        'active');
update bride set deleted_at = now() where id = '38100000-0000-4000-8000-000000000007';

insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, status) values
  ('38200000-0000-4000-8000-000000000001', '38000000-0000-4000-8000-0000000000e0', '38100000-0000-4000-8000-000000000001', '{}', null,                       'active'),
  ('38200000-0000-4000-8000-000000000002', '38000000-0000-4000-8000-0000000000e0', '38100000-0000-4000-8000-000000000002', '{}', null,                       'active'),
  ('38200000-0000-4000-8000-000000000003', '38000000-0000-4000-8000-0000000000e0', '38100000-0000-4000-8000-000000000003', '{}', date '2030-03-15',         'active'),
  ('38200000-0000-4000-8000-000000000004', '38000000-0000-4000-8000-0000000000e0', '38100000-0000-4000-8000-000000000004', '{}', date '2031-05-01',         'active'),
  ('38200000-0000-4000-8000-000000000005', '38000000-0000-4000-8000-0000000000e0', '38100000-0000-4000-8000-000000000005', '{}', date '2031-05-01',         'active'),
  ('38200000-0000-4000-8000-000000000006', '38000000-0000-4000-8000-0000000000e0', '38100000-0000-4000-8000-000000000006', '{}', jerusalem_date(now()) + 20, 'active'),
  ('38200000-0000-4000-8000-000000000007', '38000000-0000-4000-8000-0000000000e0', '38100000-0000-4000-8000-000000000007', '{}', null,                       'active');

insert into session (tenant_id, course_id, order_index, scheduled_at, status) values
  -- no-deadline courses with sessions remaining: exactly what used to trip `critical`
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000001', 1, null, 'planned'),
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000001', 2, null, 'planned'),
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000001', 3, null, 'planned'),
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000002', 1, null, 'planned'),
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000002', 2, null, 'planned'),
  -- CritEdge: 2 planned, deadline 2030-03-15.
  --   Israeli today 03-02 -> 13 days -> 1 whole week  -> 2 > 1 -> critical
  --   UTC today     03-01 -> 14 days -> 2 whole weeks -> 2 > 2 false -> none
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000003', 1, null, 'planned'),
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000003', 2, null, 'planned'),
  -- StaleEdge: cancelled at 2030-03-01 22:30Z = Israeli 03-02. Never rescheduled.
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000004', 1, timestamptz '2030-03-01 22:30:00+00', 'cancelled'),
  -- MedEdge: last done at 2030-03-01 22:30Z = Israeli 03-02.
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000005', 1, timestamptz '2030-03-01 22:30:00+00', 'done'),
  -- LiveClock: 1 planned, deadline 20 Israeli days out -> none
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000006', 1, null, 'planned'),
  ('38000000-0000-4000-8000-0000000000e0', '38200000-0000-4000-8000-000000000007', 1, null, 'planned');

-- ---------- the clock itself ----------
do $$
begin
  if jerusalem_date('2030-03-01 22:30:00+00') <> date '2030-03-02' then
    raise exception 'FAIL: jerusalem_date at Israeli midnight (IST) gave %, expected 2030-03-02',
      jerusalem_date('2030-03-01 22:30:00+00');
  end if;
  if jerusalem_date('2030-07-01 21:30:00+00') <> date '2030-07-02' then
    raise exception 'FAIL: jerusalem_date at Israeli midnight (IDT) gave %, expected 2030-07-02',
      jerusalem_date('2030-07-01 21:30:00+00');
  end if;
  if jerusalem_date('2030-03-01 21:59:59+00') <> date '2030-03-01' then
    raise exception 'FAIL: jerusalem_date one second before Israeli midnight crossed the day';
  end if;
  -- the session timezone must not leak into it
  set local timezone = 'Pacific/Kiritimati';
  if jerusalem_date('2030-03-01 22:30:00+00') <> date '2030-03-02' then
    raise exception 'FAIL: jerusalem_date depends on the session timezone';
  end if;
  raise notice 'PASS: jerusalem_date resolves Israeli civil dates at both DST offsets, independent of the session timezone';
end $$;

-- ---------- structure: one clock, invoker-rights, narrowly granted ----------
do $$
declare def text; f record; v record;
begin
  -- the view must be course_risk(jerusalem_date(now())) and read no other clock
  def := pg_get_viewdef('public.v_course_risk'::regclass, true);
  if def ilike '%current_date%' or def not ilike '%jerusalem_date(now())%' then
    raise exception 'FAIL: v_course_risk is not computed against jerusalem_date(now()): %', def;
  end if;

  select prosrc, prosecdef into f from pg_proc where oid = 'public.course_risk(date)'::regprocedure;
  if f.prosrc ilike '%current_date%' or f.prosrc ilike '%now()%'
     or f.prosrc ilike '%localtimestamp%' or f.prosrc ilike '%current_timestamp%' then
    raise exception 'FAIL: course_risk reads an ambient clock; it must use p_today only';
  end if;
  if f.prosecdef then
    raise exception 'FAIL: course_risk is SECURITY DEFINER - it would bypass RLS';
  end if;

  -- every view in public stays security_invoker (SDD §4.2)
  for v in
    select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind = 'v'
      and not coalesce(c.reloptions @> array['security_invoker=on'], false)
      and not coalesce(c.reloptions @> array['security_invoker=true'], false)
  loop
    raise exception 'FAIL: view % is not security_invoker', v.relname;
  end loop;

  for f in
    select p.oid, p.oid::regprocedure::text as sig from pg_proc p
    where p.oid in ('public.course_risk(date)'::regprocedure,
                    'public.jerusalem_date(timestamptz)'::regprocedure)
  loop
    if not has_function_privilege('authenticated', f.oid, 'execute') then
      raise exception 'FAIL: authenticated cannot execute % (v_course_risk would break)', f.sig;
    end if;
    if has_function_privilege('anon', f.oid, 'execute') then
      raise exception 'FAIL: anon can execute %', f.sig;
    end if;
    if has_function_privilege('service_role', f.oid, 'execute') then
      raise exception 'FAIL: service_role can execute % (invariant 5)', f.sig;
    end if;
  end loop;

  raise notice 'PASS: v_course_risk has one clock (jerusalem_date), course_risk is invoker-rights, all views security_invoker';
end $$;

-- ---------- tier boundaries, pinned to Israeli civil dates ----------
set role authenticated;
set request.jwt.claims = '{"sub":"38000000-0000-4000-8000-0000000000e0"}';

do $$
declare r record; got text; israeli date; utc date;
begin
  israeli := jerusalem_date('2030-03-01 22:30:00+00');                        -- 2030-03-02
  utc     := (timestamptz '2030-03-01 22:30:00+00' at time zone 'UTC')::date; -- 2030-03-01

  -- #38: critical fires on the Israeli date and not on the UTC one
  select risk_level || '/' || days_to_deadline into got
  from course_risk(israeli) where course_id = '38200000-0000-4000-8000-000000000003';
  if got is distinct from 'critical/13' then
    raise exception 'FAIL: CritEdge on the Israeli date ranked %, expected critical/13', got;
  end if;
  select risk_level || '/' || days_to_deadline into got
  from course_risk(utc) where course_id = '38200000-0000-4000-8000-000000000003';
  if got is distinct from 'none/14' then
    raise exception 'FAIL: CritEdge fixture is not discriminating (UTC date ranked %)', got;
  end if;

  -- #38: stale_cancellations counts Israeli civil days, strictly more than 7.
  -- Cancelled on Israeli 03-02: not stale on 03-09 (exactly 7), stale on 03-10.
  -- The UTC reading (03-01) would already call it stale on 03-09.
  select stale_cancellations || '/' || risk_level into got
  from course_risk(date '2030-03-09') where course_id = '38200000-0000-4000-8000-000000000004';
  if got is distinct from '0/none' then
    raise exception 'FAIL: cancellation exactly 7 Israeli days old counted stale (%)', got;
  end if;
  select stale_cancellations || '/' || risk_level into got
  from course_risk(date '2030-03-10') where course_id = '38200000-0000-4000-8000-000000000004';
  if got is distinct from '1/high' then
    raise exception 'FAIL: cancellation 8 Israeli days old not counted stale (%)', got;
  end if;

  -- #38: no_recent_session counts Israeli civil days, strictly more than 21.
  -- Done on Israeli 03-02: not medium on 03-23 (exactly 21), medium on 03-24.
  select risk_level::text into got
  from course_risk(date '2030-03-23') where course_id = '38200000-0000-4000-8000-000000000005';
  if got is distinct from 'none' then
    raise exception 'FAIL: exactly 21 Israeli days since last session ranked %', got;
  end if;
  select risk_level::text into got
  from course_risk(date '2030-03-24') where course_id = '38200000-0000-4000-8000-000000000005';
  if got is distinct from 'medium' then
    raise exception 'FAIL: 22 Israeli days since last session ranked %, expected medium', got;
  end if;

  -- #42: no deadline -> no `critical`, days_to_deadline NULL (never 0)
  for r in
    select * from (values
      ('38200000-0000-4000-8000-000000000001', 'none/-'),
      ('38200000-0000-4000-8000-000000000002', 'info/wedding_approaching')
    ) as t(course_id, want)
  loop
    select risk_level || '/' || coalesce(risk_reason_code, '-')
           || case when days_to_deadline is null then '' else '/days=' || days_to_deadline end
      into got
    from course_risk(date '2030-03-02') where course_id = r.course_id::uuid;
    if got is distinct from r.want then
      raise exception 'FAIL (#42): no-deadline course % ranked %, expected % with NULL days_to_deadline',
        r.course_id, got, r.want;
    end if;
  end loop;

  -- soft-deleted bride: her course does not rank
  if exists (select 1 from course_risk(date '2030-03-02')
             where course_id = '38200000-0000-4000-8000-000000000007') then
    raise exception 'FAIL: a soft-deleted bride''s course still ranks';
  end if;

  raise notice 'PASS: tier boundaries resolve in Israeli civil days; a course with no deadline is not critical and reports NULL days';
end $$;

-- ---------- the live view: Israeli today, whatever the session timezone ----------
-- Pacific/Kiritimati (UTC+14) and Etc/GMT+12 (UTC-12) are 26 hours apart, so
-- their `current_date`s ALWAYS differ. A view that read the session clock
-- cannot give both sessions the same days_to_deadline; this one must.
do $$
declare a int; b int; n int;
begin
  set local timezone = 'Pacific/Kiritimati';
  select days_to_deadline into a from v_course_risk where course_id = '38200000-0000-4000-8000-000000000006';
  set local timezone = 'Etc/GMT+12';
  select days_to_deadline into b from v_course_risk where course_id = '38200000-0000-4000-8000-000000000006';
  -- LiveClock's deadline was seeded as jerusalem_date(now()) + 20
  if a is distinct from 20 or b is distinct from 20 then
    raise exception 'FAIL: v_course_risk days_to_deadline depends on the session timezone (UTC+14: %, UTC-12: %, want 20)', a, b;
  end if;

  -- #42 through the view: the null deadline is null, never 0, never critical
  select count(*) into n from v_course_risk
  where course_id in ('38200000-0000-4000-8000-000000000001', '38200000-0000-4000-8000-000000000002')
    and (days_to_deadline is not null or risk_level = 'critical');
  if n <> 0 then
    raise exception 'FAIL (#42): v_course_risk reports a deadline-less course as critical or with a day count';
  end if;

  -- the view is exactly course_risk on the Israeli date
  select count(*) into n from (
    (select * from v_course_risk except select * from course_risk(jerusalem_date(now())))
    union all
    (select * from course_risk(jerusalem_date(now())) except select * from v_course_risk)
  ) diff;
  if n <> 0 then
    raise exception 'FAIL: v_course_risk differs from course_risk(jerusalem_date(now())) in % rows', n;
  end if;

  -- RLS applies inside the function: tenant E sees only its own rows
  select count(*) into n from course_risk(jerusalem_date(now()))
  where tenant_id <> '38000000-0000-4000-8000-0000000000e0';
  if n <> 0 then raise exception 'FAIL: course_risk leaked % rows across tenants', n; end if;

  raise notice 'PASS: v_course_risk counts days on the Israeli clock regardless of session timezone';
end $$;

-- tenant A cannot reach tenant E's rows through the function either
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
declare n int;
begin
  select count(*) into n from course_risk(date '2030-03-02')
  where course_id = '38200000-0000-4000-8000-000000000003';
  if n <> 0 then raise exception 'FAIL: tenant A read tenant E risk by course_id'; end if;
  select count(*) into n from course_risk(jerusalem_date(now()));
  if n <> 6 then raise exception 'FAIL: tenant A sees % course_risk rows, expected its own 6', n; end if;
  raise notice 'PASS: course_risk is tenant-isolated by RLS, including by course_id';
end $$;

-- ---------- the nightly job's reading (§8.4) ----------
-- pg_cron runs as the database owner, outside any JWT, in a UTC session, and
-- reads v_course_risk directly. Assert the corrected tiers from exactly that
-- position: superuser, no claims, a session timezone far from Israel.
reset role;
reset request.jwt.claims;
do $$
declare r record; got text;
begin
  set local timezone = 'Etc/GMT+12';
  for r in
    select * from (values
      -- the original five §8.1 fixtures (tenant A)
      ('a2000000-0000-4000-8000-0000000000c1','critical/wont_finish_in_time'),
      ('a2000000-0000-4000-8000-0000000000d1','high/cancelled_not_rescheduled'),
      ('a2000000-0000-4000-8000-0000000000e1','medium/no_recent_session'),
      ('a2000000-0000-4000-8000-0000000000f1','info/wedding_approaching'),
      ('a2000000-0000-4000-8000-00000000000b','none/-'),
      -- #42 (tenant E)
      -- (no wedding, no deadline, three sessions left: 0001 called this critical)
      ('38200000-0000-4000-8000-000000000001','none/-')
    ) as t(course_id, want)
  loop
    select risk_level || '/' || coalesce(risk_reason_code, '-') into got
    from v_course_risk where course_id = r.course_id::uuid;
    if got is distinct from r.want then
      raise exception 'FAIL: nightly-job read of course % gave %, expected %', r.course_id, got, r.want;
    end if;
  end loop;

  select days_to_deadline::text into got from v_course_risk
  where course_id = '38200000-0000-4000-8000-000000000006';
  if got is distinct from '20' then
    raise exception 'FAIL: nightly-job read of LiveClock gave % days, expected 20', got;
  end if;

  raise notice 'PASS: the nightly job''s position (owner, no JWT, foreign session timezone) reads the corrected tiers';
end $$;
reset timezone;
-- =============================================================
-- END #38 + #42
-- =============================================================

-- =============================================================
-- BEGIN #35 — today_screen: one aggregated query, one access_log fan-out
-- Requires migrations 0003 (course_risk) and 0004_today_screen.sql.
-- =============================================================
-- Tenants (literal: psql does not interpolate :vars inside DO blocks):
--   F = 35000000-0000-4000-8000-0000000000f0  the caller
--   G = 35000000-0000-4000-8000-0000000000a0  another tenant, must never appear
--   H = 35000000-0000-4000-8000-0000000000b0  a tenant with no brides yet
-- p_today = 2030-05-10 (Israel is on IDT, UTC+3). Sessions sit on both sides
-- of Israeli midnight so the UTC reading of "today" selects different rows.

reset role;
reset request.jwt.claims;
set timezone = 'UTC';

insert into instructor (id, full_name, phone) values
  ('35000000-0000-4000-8000-0000000000f0', 'Fruma (tenant F, #35)', '050-0000035'),
  ('35000000-0000-4000-8000-0000000000a0', 'Gila (tenant G, #35)',  '050-0000036'),
  ('35000000-0000-4000-8000-0000000000b0', 'Hadas (tenant H, #35)', '050-0000037');

insert into bride (id, tenant_id, first_name, last_name, phone, wedding_date, status) values
  -- F1: active course, session today, stale cancellation, open balance
  ('35100000-0000-4000-8000-0000000000f1', '35000000-0000-4000-8000-0000000000f0', 'Avigail', 'Peretz',  '+972500000351', date '2030-07-15', 'active'),
  -- F2: active course with no deadline, session just after Israeli midnight, fully paid
  ('35100000-0000-4000-8000-0000000000f2', '35000000-0000-4000-8000-0000000000f0', 'Racheli', 'Mizrahi', '+972500000352', date '2030-08-01', 'active'),
  -- F3: completed course with an open balance only
  ('35100000-0000-4000-8000-0000000000f3', '35000000-0000-4000-8000-0000000000f0', 'Tamar',   'Aviv',    '+972500000353', date '2030-03-01', 'completed'),
  -- F4: active course whose only session is TOMORROW in Israel (today in UTC)
  ('35100000-0000-4000-8000-0000000000f4', '35000000-0000-4000-8000-0000000000f0', 'Shira',   'Levi',    '+972500000354', date '2030-10-01', 'active'),
  -- F5: a lead with no course — nothing about her is in the document
  ('35100000-0000-4000-8000-0000000000f5', '35000000-0000-4000-8000-0000000000f0', 'Leah',    null,      '+972500000355', null,             'lead'),
  -- F6: soft-deleted, with an active course, a session today and a balance
  ('35100000-0000-4000-8000-0000000000f6', '35000000-0000-4000-8000-0000000000f0', 'Deleted', null,      '+972500000356', date '2030-06-01', 'active'),
  -- G1: tenant G's bride, shaped to appear in every section if RLS failed
  ('35100000-0000-4000-8000-0000000000a1', '35000000-0000-4000-8000-0000000000a0', 'Gviria',  'Other',   '+972500000361', date '2030-05-20', 'active');
update bride set deleted_at = now() where id = '35100000-0000-4000-8000-0000000000f6';

insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, agreed_price, status) values
  ('35200000-0000-4000-8000-0000000000f1', '35000000-0000-4000-8000-0000000000f0', '35100000-0000-4000-8000-0000000000f1', '{}', date '2030-06-30', 3000, 'active'),
  ('35200000-0000-4000-8000-0000000000f2', '35000000-0000-4000-8000-0000000000f0', '35100000-0000-4000-8000-0000000000f2', '{}', null,              1000, 'active'),
  ('35200000-0000-4000-8000-0000000000f3', '35000000-0000-4000-8000-0000000000f0', '35100000-0000-4000-8000-0000000000f3', '{}', date '2030-02-15', 2000, 'completed'),
  ('35200000-0000-4000-8000-0000000000f4', '35000000-0000-4000-8000-0000000000f0', '35100000-0000-4000-8000-0000000000f4', '{}', date '2030-09-01', null, 'active'),
  ('35200000-0000-4000-8000-0000000000f6', '35000000-0000-4000-8000-0000000000f0', '35100000-0000-4000-8000-0000000000f6', '{}', date '2030-05-20', 900,  'active'),
  -- F1's earlier, cancelled course: owes nothing on this screen
  ('35200000-0000-4000-8000-0000000000f7', '35000000-0000-4000-8000-0000000000f0', '35100000-0000-4000-8000-0000000000f1', '{}', date '2030-01-01', 5000, 'cancelled'),
  ('35200000-0000-4000-8000-0000000000a1', '35000000-0000-4000-8000-0000000000a0', '35100000-0000-4000-8000-0000000000a1', '{}', date '2030-05-15', 4000, 'active');

insert into session (id, tenant_id, course_id, order_index, scheduled_at, location, status) values
  -- F1: done, stale-cancelled (Israeli 05-02: stale on 05-10, not on 05-09), today, future
  ('35300000-0000-4000-8000-0000000000f1', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1', 1, timestamptz '2030-05-01 15:00:00+00', 'Herzl 14', 'done'),
  ('35300000-0000-4000-8000-0000000000f2', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1', 2, timestamptz '2030-05-02 10:00:00+00', 'Herzl 14', 'cancelled'),
  ('35300000-0000-4000-8000-0000000000f3', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1', 3, timestamptz '2030-05-10 14:00:00+00', 'Herzl 14', 'planned'),
  ('35300000-0000-4000-8000-0000000000f4', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1', 4, timestamptz '2030-05-17 14:00:00+00', 'Herzl 14', 'planned'),
  -- F2: 2030-05-09 21:30Z = 05-10 00:30 in Israel -> TODAY (UTC would say yesterday)
  ('35300000-0000-4000-8000-0000000000f5', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f2', 1, timestamptz '2030-05-09 21:30:00+00', 'Zoom',     'planned'),
  -- F4: 2030-05-10 21:30Z = 05-11 00:30 in Israel -> NOT today (UTC would say today)
  ('35300000-0000-4000-8000-0000000000f6', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f4', 1, timestamptz '2030-05-10 21:30:00+00', null,       'planned'),
  -- F1 today but cancelled: not a meeting that is happening
  ('35300000-0000-4000-8000-0000000000f7', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1', 5, timestamptz '2030-05-10 08:00:00+00', null,       'cancelled'),
  -- F6 (deleted bride): today
  ('35300000-0000-4000-8000-0000000000f8', '35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f6', 1, timestamptz '2030-05-10 09:00:00+00', null,       'planned'),
  -- G1: today
  ('35300000-0000-4000-8000-0000000000a1', '35000000-0000-4000-8000-0000000000a0', '35200000-0000-4000-8000-0000000000a1', 1, timestamptz '2030-05-10 12:00:00+00', 'Elsewhere', 'planned');

insert into payment (tenant_id, course_id, amount, currency, method, paid_at) values
  ('35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1', 1000, 'ILS', 'bit',      date '2030-05-01'),
  ('35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1',  500, 'ILS', 'check',    date '2030-05-20'),  -- post-dated: not paid yet on 05-10
  ('35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f1',  100, 'USD', 'transfer', date '2030-05-01'),  -- foreign currency: excluded, counted
  ('35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f2', 1000, 'ILS', 'cash',     date '2030-04-01'),  -- F2 fully paid
  ('35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f3',  600, 'ILS', 'cash',     date '2030-01-10'),
  ('35000000-0000-4000-8000-0000000000a0', '35200000-0000-4000-8000-0000000000a1',  250, 'ILS', 'cash',     date '2030-05-01');
-- F8: a completed course fully paid in ILS, plus one USD payment. She owes
-- nothing and is in no list, but her USD payment is counted into
-- other_currency_payment_count, so her data IS in the document and she must
-- be logged (security review of #35).
insert into bride (id, tenant_id, first_name, status) values
  ('35100000-0000-4000-8000-0000000000f8', '35000000-0000-4000-8000-0000000000f0', 'Paid', 'completed');
insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, agreed_price, status) values
  ('35200000-0000-4000-8000-0000000000f8', '35000000-0000-4000-8000-0000000000f0', '35100000-0000-4000-8000-0000000000f8', '{}', date '2030-01-01', 800, 'completed');
insert into payment (tenant_id, course_id, amount, currency, method, paid_at) values
  ('35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f8', 800, 'ILS', 'cash',     date '2029-12-01'),
  ('35000000-0000-4000-8000-0000000000f0', '35200000-0000-4000-8000-0000000000f8',  50, 'USD', 'transfer', date '2029-12-01');
-- Expected for F on 2030-05-10: F1 owes 3000-1000 = 2000, F3 owes 2000-600 = 1400
-- -> outstanding_total 3400.00 over 2 courses / 2 brides; 2 foreign-currency
-- payments (F1's and F8's).

-- ---------- shape: invoker-rights function, pinned search_path, narrow grants ----------
do $$
declare f pg_proc%rowtype;
begin
  select * into f from pg_proc where oid = to_regprocedure('public.today_screen(date,text)');
  if f.oid is null then raise exception 'FAIL: today_screen(date, text) is missing'; end if;
  if f.prosecdef then
    raise exception 'FAIL: today_screen is SECURITY DEFINER - RLS would not apply (invariant 1)';
  end if;
  if f.prokind <> 'f' then raise exception 'FAIL: today_screen is not a plain function'; end if;
  if f.prorettype <> 'jsonb'::regtype then raise exception 'FAIL: today_screen does not return jsonb'; end if;
  if f.proconfig is null
     or not exists (select 1 from unnest(f.proconfig) c where c like 'search_path=%') then
    raise exception 'FAIL: today_screen does not pin search_path';
  end if;
  if exists (select 1 from unnest(f.proargnames) a where a in ('p_id','p_instructor_id','p_tenant_id')) then
    raise exception 'FAIL: today_screen takes a caller-supplied tenant id';
  end if;
  if not has_function_privilege('authenticated', f.oid, 'execute') then
    raise exception 'FAIL: authenticated cannot execute today_screen';
  end if;
  if has_function_privilege('anon', f.oid, 'execute') then
    raise exception 'FAIL: anon can execute today_screen';
  end if;
  if has_function_privilege('service_role', f.oid, 'execute') then
    raise exception 'FAIL: service_role can execute today_screen (invariant 5)';
  end if;
  if exists (select 1 from aclexplode(f.proacl) a where a.grantee = 0) then
    raise exception 'FAIL: today_screen is executable by PUBLIC';
  end if;
  raise notice 'PASS: today_screen is invoker-rights, returns jsonb, search_path-pinned, granted only to authenticated';
end $$;

-- ---------- the document, as tenant F ----------
set role authenticated;
set request.jwt.claims = '{"sub":"35000000-0000-4000-8000-0000000000f0"}';

create temp table today35 (label text primary key, doc jsonb);

do $$
declare doc jsonb; got text; c jsonb; s jsonb;
begin
  doc := today_screen(date '2030-05-10', '35500000-0000-4000-8000-000000000510');
  insert into today35 values ('f0510', doc);

  -- top-level and per-element key sets are the contract (lib/data/today.ts)
  select string_agg(k, ',' order by k) into got from jsonb_object_keys(doc) k;
  if got <> 'courses,payments,sessions_today,timezone,today' then
    raise exception 'FAIL: today_screen top-level keys changed -> %', got;
  end if;
  if doc ->> 'today' <> '2030-05-10' or doc ->> 'timezone' <> 'Asia/Jerusalem' then
    raise exception 'FAIL: today/timezone not echoed (% / %)', doc ->> 'today', doc ->> 'timezone';
  end if;

  -- courses: the aggregate, never the verdict
  if jsonb_typeof(doc -> 'courses') <> 'array' then raise exception 'FAIL: courses is not an array'; end if;
  for c in select * from jsonb_array_elements(doc -> 'courses') loop
    select string_agg(k, ',' order by k) into got from jsonb_object_keys(c) k;
    if got <> 'bride_first_name,bride_id,bride_last_name,course_id,last_done_at,last_done_on,'
              'sessions_done,sessions_remaining,stale_cancellations,target_end_date,wedding_date' then
      raise exception 'FAIL: courses[] keys changed -> %', got;
    end if;
    if c ? 'risk_level' or c ? 'risk_reason_code' or c ? 'days_to_deadline' then
      raise exception 'FAIL: today_screen returned the risk verdict, not the aggregate';
    end if;
  end loop;

  -- every active course of a live bride, in order: target_end_date nulls last
  select string_agg(e ->> 'course_id', ',' order by ord) into got
  from jsonb_array_elements(doc -> 'courses') with ordinality as t(e, ord);
  if got is distinct from '35200000-0000-4000-8000-0000000000f1,'
                          '35200000-0000-4000-8000-0000000000f4,'
                          '35200000-0000-4000-8000-0000000000f2' then
    raise exception 'FAIL: courses list is %, expected F1, F4, F2 (active, live brides only)', got;
  end if;

  select e into c from jsonb_array_elements(doc -> 'courses') e
  where e ->> 'course_id' = '35200000-0000-4000-8000-0000000000f1';
  if (c ->> 'sessions_remaining')::int <> 2 or (c ->> 'sessions_done')::int <> 1
     or (c ->> 'stale_cancellations')::int <> 1
     or c ->> 'last_done_on' <> '2030-05-01'
     or c ->> 'target_end_date' <> '2030-06-30'
     or c ->> 'wedding_date' <> '2030-07-15'
     or c ->> 'bride_first_name' <> 'Avigail' then
    raise exception 'FAIL: F1 aggregate is wrong: %', c;
  end if;
  if jsonb_typeof(c -> 'sessions_remaining') <> 'number' then
    raise exception 'FAIL: counts must be JSON numbers';
  end if;

  select e into c from jsonb_array_elements(doc -> 'courses') e
  where e ->> 'course_id' = '35200000-0000-4000-8000-0000000000f2';
  if jsonb_typeof(c -> 'target_end_date') <> 'null' then
    raise exception 'FAIL: a missing deadline must arrive as JSON null (#42)';
  end if;

  -- sessions_today: the Israeli day, planned/done only, live brides only
  if jsonb_typeof(doc -> 'sessions_today') <> 'array' then raise exception 'FAIL: sessions_today is not an array'; end if;
  for s in select * from jsonb_array_elements(doc -> 'sessions_today') loop
    select string_agg(k, ',' order by k) into got from jsonb_object_keys(s) k;
    if got <> 'bride_first_name,bride_id,bride_last_name,bride_phone,course_id,duration_minutes,'
              'location,order_index,scheduled_at,session_id,status' then
      raise exception 'FAIL: sessions_today[] keys changed -> %', got;
    end if;
  end loop;
  select string_agg(e ->> 'session_id', ',' order by ord) into got
  from jsonb_array_elements(doc -> 'sessions_today') with ordinality as t(e, ord);
  if got is distinct from '35300000-0000-4000-8000-0000000000f5,35300000-0000-4000-8000-0000000000f3' then
    raise exception 'FAIL: sessions_today is %, expected F2 00:30 then F1 17:00 (Israeli day, not UTC day)', got;
  end if;

  -- payments: one number, as a decimal string
  select string_agg(k, ',' order by k) into got from jsonb_object_keys(doc -> 'payments') k;
  if got <> 'currency,open_bride_count,open_course_count,other_currency_payment_count,outstanding_total' then
    raise exception 'FAIL: payments keys changed -> %', got;
  end if;
  if jsonb_typeof(doc -> 'payments' -> 'outstanding_total') <> 'string' then
    raise exception 'FAIL: outstanding_total must be a decimal string, never a float';
  end if;
  got := concat_ws('/', doc #>> '{payments,currency}', doc #>> '{payments,outstanding_total}',
                   doc #>> '{payments,open_course_count}', doc #>> '{payments,open_bride_count}',
                   doc #>> '{payments,other_currency_payment_count}');
  if got <> 'ILS/3400.00/2/2/2' then
    raise exception 'FAIL: payments summary is %, expected ILS/3400.00/2/2/2', got;
  end if;

  raise notice 'PASS: today_screen returns risk aggregate, Israeli-day sessions and payment total in one documented jsonb shape';
end $$;

-- ---------- RLS: nothing of tenant G, by id or by content ----------
do $$
declare doc jsonb := (select doc from today35 where label = 'f0510');
begin
  if doc::text like '%35000000-0000-4000-8000-0000000000a0%'
     or doc::text like '%35100000-0000-4000-8000-0000000000a1%'
     or doc::text like '%35200000-0000-4000-8000-0000000000a1%'
     or doc::text like '%35300000-0000-4000-8000-0000000000a1%'
     or doc::text like '%Gviria%' or doc::text like '%Elsewhere%' then
    raise exception 'FAIL: tenant F''s today_screen contains tenant G data';
  end if;
  if doc::text like '%35100000-0000-4000-8000-0000000000f6%' or doc::text like '%Deleted%' then
    raise exception 'FAIL: today_screen shows a soft-deleted bride';
  end if;
  raise notice 'PASS: today_screen under tenant F''s JWT returns nothing belonging to tenant G';
end $$;

-- ---------- access_log: one row per bride in the document, same request ----------
do $$
declare n int; got text;
begin
  select count(*), string_agg(bride_id::text, ',' order by bride_id) into n, got
  from access_log where request_id = '35500000-0000-4000-8000-000000000510';
  -- F1 (courses, sessions, payments), F2 (courses, sessions), F3 (payments),
  -- F4 (courses), F8 (other_currency_payment_count only). Not F5 (nothing
  -- about her is in the document), not F6 (soft-deleted).
  if got is distinct from '35100000-0000-4000-8000-0000000000f1,35100000-0000-4000-8000-0000000000f2,'
                          '35100000-0000-4000-8000-0000000000f3,35100000-0000-4000-8000-0000000000f4,'
                          '35100000-0000-4000-8000-0000000000f8' then
    raise exception 'FAIL: access_log fan-out is [%] (% rows), expected F1..F4 and F8 once each', got, n;
  end if;
  select count(*) into n from access_log
  where request_id = '35500000-0000-4000-8000-000000000510'
    and not (tenant_id = auth.uid() and actor_kind = 'instructor' and actor_id = auth.uid()
             and action = 'read' and resource = 'today_screen');
  if n <> 0 then raise exception 'FAIL: % access_log rows are mis-attributed', n; end if;
  raise notice 'PASS: access_log gets exactly one row per bride in the document, attributed to the instructor';
end $$;

-- ---------- p_today is honoured, not decorative ----------
do $$
declare doc jsonb; got text;
begin
  doc := today_screen(date '2030-05-09', '35500000-0000-4000-8000-000000000509');
  -- F1's cancellation (Israeli 05-02) is exactly 7 days old on 05-09: not stale
  select e ->> 'stale_cancellations' into got from jsonb_array_elements(doc -> 'courses') e
  where e ->> 'course_id' = '35200000-0000-4000-8000-0000000000f1';
  if got is distinct from '0' then
    raise exception 'FAIL: stale_cancellations on 2030-05-09 is %, expected 0 (p_today ignored?)', got;
  end if;
  -- no session falls on Israeli 05-09 (F2's 21:30Z is already 05-10 in Israel)
  if jsonb_array_length(doc -> 'sessions_today') <> 0 then
    raise exception 'FAIL: sessions_today on 2030-05-09 is %, expected none', doc -> 'sessions_today';
  end if;

  -- the post-dated cheque counts once its date has passed: F1 then owes 1500
  doc := today_screen(date '2030-05-20', '35500000-0000-4000-8000-000000000520');
  if doc #>> '{payments,outstanding_total}' <> '2900.00' then
    raise exception 'FAIL: outstanding on 2030-05-20 is %, expected 2900.00', doc #>> '{payments,outstanding_total}';
  end if;
  raise notice 'PASS: p_today drives stale cancellations, the Israeli day of sessions and which payments count';
end $$;

-- ---------- refusals ----------
do $$
declare n int;
begin
  begin
    perform today_screen(null, '35500000-0000-4000-8000-0000000000e1');
    raise exception 'FAIL: today_screen accepted a null p_today';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform today_screen(date '2030-05-10', '  ');
    raise exception 'FAIL: today_screen accepted a blank request id';
  exception when sqlstate '22023' then null;
  end;

  -- request_id is written into access_log verbatim: it must be an identifier,
  -- never a carrier for content (security review of #35)
  begin
    perform today_screen(date '2030-05-10', 'Gviria Other is pregnant, see notes');
    raise exception 'FAIL: today_screen accepted free text as a request id';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform today_screen(date '2030-05-10', 'req-35-f-0510');
    raise exception 'FAIL: today_screen accepted a non-uuid request id';
  exception when sqlstate '22023' then null;
  end;
  begin
    -- a uuid with content smuggled after it
    perform today_screen(date '2030-05-10', '35500000-0000-4000-8000-000000000510 pregnant');
    raise exception 'FAIL: today_screen accepted a uuid with trailing text';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform today_screen(date '2030-05-10', E'35500000-0000-4000-8000-000000000510\npregnant');
    raise exception 'FAIL: today_screen accepted a uuid followed by a newline and text';
  exception when sqlstate '22023' then null;
  end;

  -- an impersonated support session must not be logged as the instructor
  perform set_config('request.jwt.claims',
    '{"sub":"35000000-0000-4000-8000-0000000000f0","impersonated_by":"5e000000-0000-4000-8000-000000000001"}', true);
  begin
    perform today_screen(date '2030-05-10', '35500000-0000-4000-8000-0000000000e2');
    raise exception 'FAIL: today_screen ran under an impersonated session';
  exception when sqlstate '42501' then null;
  end;

  perform set_config('request.jwt.claims', '{}', true);
  begin
    perform today_screen(date '2030-05-10', '35500000-0000-4000-8000-0000000000e3');
    raise exception 'FAIL: today_screen ran without an authenticated caller';
  exception when sqlstate '28000' then null;
  end;
end $$;

-- ---------- tenant G sees only its own; tenant H (no brides) logs nothing ----------
set request.jwt.claims = '{"sub":"35000000-0000-4000-8000-0000000000a0"}';
do $$
declare doc jsonb; n int;
begin
  doc := today_screen(date '2030-05-10', '35500000-0000-4000-8000-00000000A510');
  if doc::text like '%35000000-0000-4000-8000-0000000000f0%' or doc::text like '%Avigail%' then
    raise exception 'FAIL: tenant G''s today_screen contains tenant F data';
  end if;
  if jsonb_array_length(doc -> 'courses') <> 1 or jsonb_array_length(doc -> 'sessions_today') <> 1
     or doc #>> '{payments,outstanding_total}' <> '3750.00' then
    raise exception 'FAIL: tenant G document is wrong: %', doc;
  end if;
  select count(*) into n from access_log where request_id like '35500000-%';
  if n <> 1 then
    raise exception 'FAIL: tenant G sees % of the #35 access_log rows, expected only its own 1', n;
  end if;
  -- an upper-case uuid is accepted and stored in canonical lower case
  select count(*) into n from access_log where request_id = '35500000-0000-4000-8000-00000000a510';
  if n <> 1 then
    raise exception 'FAIL: request id was not stored lower-cased';
  end if;
end $$;

set request.jwt.claims = '{"sub":"35000000-0000-4000-8000-0000000000b0"}';
do $$
declare doc jsonb; n int;
begin
  doc := today_screen(date '2030-05-10', '35500000-0000-4000-8000-00000000b510');
  if doc -> 'courses' <> '[]'::jsonb or doc -> 'sessions_today' <> '[]'::jsonb
     or doc #>> '{payments,outstanding_total}' <> '0.00'
     or (doc #>> '{payments,open_course_count}')::int <> 0 then
    raise exception 'FAIL: empty tenant document is %, expected empty arrays and 0.00', doc;
  end if;
  select count(*) into n from access_log where request_id = '35500000-0000-4000-8000-00000000b510';
  if n <> 0 then raise exception 'FAIL: an empty Today wrote % access_log rows; nothing was disclosed', n; end if;
  raise notice 'PASS: tenant G sees only its own Today; an empty Today is well-formed and logs nothing';
end $$;

-- ---------- counted as superuser: the refusals logged nothing, G1 never logged under F ----------
reset role;
reset request.jwt.claims;
do $$
declare n int;
begin
  select count(*) into n from access_log
  where request_id in ('35500000-0000-4000-8000-0000000000e1', '  ', '35500000-0000-4000-8000-0000000000e2', '35500000-0000-4000-8000-0000000000e3',
                       'Gviria Other is pregnant, see notes', 'req-35-f-0510')
     or request_id like '%pregnant%'
     or (resource = 'today_screen'
         and request_id !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$');
  if n <> 0 then raise exception 'FAIL: a refused today_screen call wrote % access_log rows', n; end if;
  select count(*) into n from access_log
  where request_id like '35500000-%' and bride_id = '35100000-0000-4000-8000-0000000000a1'
    and tenant_id <> '35000000-0000-4000-8000-0000000000a0';
  if n <> 0 then raise exception 'FAIL: tenant G''s bride was logged under another tenant'; end if;
  raise notice 'PASS: refused calls write nothing; every fan-out row belongs to its caller''s tenant';
end $$;

drop table today35;
reset timezone;
-- =============================================================
-- END #35
-- =============================================================

-- =============================================================
-- BEGIN #31 / #34 — platform default grants; session_record's private columns
-- Requires migrations 0005_revoke_platform_default_grants.sql and
-- 0006_session_record_audited_reader.sql, and the default-privilege
-- emulation at the end of schema.bootstrap.sql (without it the #31
-- assertions would pass vacuously).
-- =============================================================
-- Literal ids, as in the #36 section (psql does not interpolate :vars in DO):
--   tenant A  a0000000-0000-4000-8000-000000000001   session a3...0001 (has a record)
--   tenant B  b0000000-0000-4000-8000-000000000002   session b3...0001 (has a record)
--   support engineer (impersonating A)  e0000000-0000-4000-8000-0000000000e1
--   request ids 11111111-0000-4000-8000-00000000000N

-- ---------- #31: anon holds nothing in `public` ----------
do $$
declare rel text; r record;
begin
  -- The bride-data relations, named, so the acceptance criterion is literal...
  foreach rel in array array[
    'instructor','curriculum','curriculum_topic','bride','course','session',
    'session_record','material','payment','message_template','message_log',
    'blackout_date','access_log','portal_session_view','v_course_risk']
  loop
    if to_regclass('public.' || rel) is null then
      raise exception 'FAIL: expected relation public.% is missing', rel;
    end if;
    if has_table_privilege('anon', 'public.' || rel,
         'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_any_column_privilege('anon', 'public.' || rel, 'SELECT,INSERT,UPDATE,REFERENCES') then
      raise exception 'FAIL: anon holds a privilege on bride-data relation %', rel;
    end if;
  end loop;

  -- ...and every relation, sequence and function in `public`, so an object a
  -- later migration adds without following 0005's rule fails here too.
  for r in
    select c.oid::regclass as obj, c.relkind
    from pg_class c
    where c.relnamespace = 'public'::regnamespace
      and c.relkind in ('r','p','v','m','f','S')
      and not exists (select 1 from pg_depend d where d.classid = 'pg_class'::regclass
                      and d.objid = c.oid and d.deptype = 'e')
  loop
    if r.relkind = 'S' then
      if has_sequence_privilege('anon', r.obj, 'USAGE,SELECT,UPDATE') then
        raise exception 'FAIL: anon holds a privilege on sequence %', r.obj;
      end if;
      if has_sequence_privilege('authenticated', r.obj, 'USAGE,SELECT,UPDATE') then
        raise exception 'FAIL: authenticated holds a privilege on sequence %', r.obj;
      end if;
    else
      if has_table_privilege('anon', r.obj, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
         or has_any_column_privilege('anon', r.obj, 'SELECT,INSERT,UPDATE,REFERENCES') then
        raise exception 'FAIL: anon holds a privilege on %', r.obj;
      end if;
      -- TRUNCATE would erase access_log past its missing DELETE policy (RLS
      -- does not govern TRUNCATE); REFERENCES/TRIGGER are never needed.
      if has_table_privilege('authenticated', r.obj, 'TRUNCATE,REFERENCES,TRIGGER') then
        raise exception 'FAIL: authenticated holds TRUNCATE/REFERENCES/TRIGGER on %', r.obj;
      end if;
      if r.relkind in ('v','m')
         and has_table_privilege('authenticated', r.obj, 'INSERT,UPDATE,DELETE') then
        raise exception 'FAIL: authenticated can write through view %', r.obj;
      end if;
    end if;
  end loop;

  -- has_function_privilege('anon', ...) includes what anon inherits from
  -- PUBLIC, which is how a function created with default ACLs leaks.
  for r in
    select p.oid::regprocedure as fn
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.prokind in ('f','p')
      and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass
                      and d.objid = p.oid and d.deptype = 'e')
  loop
    if has_function_privilege('anon', r.fn, 'EXECUTE') then
      raise exception 'FAIL: anon (directly or via PUBLIC) can execute %', r.fn;
    end if;
  end loop;

  raise notice 'PASS: anon holds no privilege on any relation, sequence or function in public; authenticated holds no TRUNCATE/REFERENCES/TRIGGER, no view writes, no sequences';
end $$;

-- ---------- #31: objects created later are closed by default ----------
-- Behavioural, not catalogue-reading: create one of each as the migration
-- role, inspect what the defaults gave them, and roll back. The migration
-- role is whoever owns the schema's tables — the superuser in the default
-- run, pinkas_migrator under SCHEMA_TEST_AS_MIGRATOR=1 — because default
-- privileges belong to the role that creates the object.
begin;
select format('set local role %I', relowner::regrole)
from pg_class where oid = 'public.bride'::regclass
\gexec
create table public.probe31 (id int primary key);
create sequence public.probe31_seq;
create function public.probe31_fn() returns int language sql as 'select 1';
do $$
begin
  if has_table_privilege('anon', 'public.probe31', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
     or has_table_privilege('authenticated', 'public.probe31', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
    raise exception 'FAIL: a new table defaults to privileges for anon or authenticated';
  end if;
  if has_sequence_privilege('anon', 'public.probe31_seq', 'USAGE,SELECT,UPDATE')
     or has_sequence_privilege('authenticated', 'public.probe31_seq', 'USAGE,SELECT,UPDATE') then
    raise exception 'FAIL: a new sequence defaults to privileges for anon or authenticated';
  end if;
  if has_function_privilege('anon', 'public.probe31_fn()', 'EXECUTE')
     or has_function_privilege('authenticated', 'public.probe31_fn()', 'EXECUTE') then
    raise exception 'FAIL: a new function defaults to EXECUTE for anon/authenticated/PUBLIC';
  end if;
  -- service_role: 0005 kept its platform defaults; portal_database_login (#53) revoked them.
  -- The #53 section probes service_role, portal_reader and portal_owner on
  -- objects created after every migration, and proves there that the
  -- bootstrap's platform emulation is active (without which every assertion
  -- here would be vacuous).
  if has_table_privilege('service_role', 'public.probe31', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
     or has_sequence_privilege('service_role', 'public.probe31_seq', 'USAGE,SELECT,UPDATE')
     or has_function_privilege('service_role', 'public.probe31_fn()', 'EXECUTE') then
    raise exception 'FAIL: a new object defaults to privileges for service_role (portal_database_login revokes them)';
  end if;
  raise notice 'PASS: new tables, sequences and functions grant nothing to anon, authenticated or service_role';
end $$;
rollback;

-- ---------- #31 → #53: service_role's table privileges ----------
-- 0005 kept service_role's platform grants as a recorded decision; portal_database_login
-- (#53, ADR-0010) reversed it. The full enumeration — every relation,
-- sequence and function in `public` — is in the #53 section.

-- ---------- #31: service_role cannot erase or rewrite the audit trail ----------
-- It holds BYPASSRLS, so privileges are the only thing between a service
-- key and access_log. Since portal_database_login it cannot even append or read.
do $$
declare p text;
begin
  foreach p in array array['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','TRIGGER','REFERENCES'] loop
    if has_table_privilege('service_role', 'public.access_log', p) then
      raise exception 'FAIL: service_role holds % on access_log', p;
    end if;
  end loop;
end $$;
set role service_role;
do $$
begin
  begin
    delete from access_log;
    raise exception 'FAIL: service_role deleted from access_log';
  exception when insufficient_privilege then null;
  end;
  begin
    update access_log set action = 'rewritten';
    raise exception 'FAIL: service_role rewrote access_log';
  exception when insufficient_privilege then null;
  end;
  begin
    truncate access_log;
    raise exception 'FAIL: service_role truncated access_log';
  exception when insufficient_privilege then null;
  end;
  raise notice 'PASS: service_role can neither read, append to, update, delete nor truncate access_log';
end $$;
reset role;

-- ---------- #34: the shape that makes the reader safe ----------
do $$
declare f pg_proc%rowtype; owner pg_roles%rowtype; col text; n int;
begin
  -- the owner role
  select * into owner from pg_roles where rolname = 'session_record_reader';
  if not found then raise exception 'FAIL: role session_record_reader is missing'; end if;
  if owner.rolbypassrls then raise exception 'FAIL: session_record_reader has BYPASSRLS'; end if;
  if owner.rolsuper     then raise exception 'FAIL: session_record_reader is a superuser'; end if;
  if owner.rolcanlogin  then raise exception 'FAIL: session_record_reader can log in'; end if;
  if not pg_has_role('session_record_reader', 'authenticated', 'USAGE') then
    raise exception 'FAIL: session_record_reader does not inherit authenticated - the tenant policies would not apply to it';
  end if;
  if pg_has_role('authenticated', 'session_record_reader', 'MEMBER')
     or pg_has_role('anon', 'session_record_reader', 'MEMBER')
     or pg_has_role('service_role', 'session_record_reader', 'MEMBER') then
    raise exception 'FAIL: an API role can SET ROLE to session_record_reader';
  end if;
  -- RLS does not apply to a table's owner: owning any table would let the
  -- reader see every tenant's rows of it.
  select count(*) into n from pg_class where relowner = owner.oid;
  if n <> 0 then raise exception 'FAIL: session_record_reader owns % relation(s)', n; end if;
  -- CREATE on public is lent for the ALTER ... OWNER hand-over only.
  if has_schema_privilege('session_record_reader', 'public', 'CREATE') then
    raise exception 'FAIL: session_record_reader kept CREATE on schema public after the hand-over';
  end if;
  select count(*) into n from pg_proc where proowner = owner.oid;
  if n <> 1 then raise exception 'FAIL: session_record_reader owns % functions, expected only the reader', n; end if;

  -- the reader
  select * into f from pg_proc
  where oid = to_regprocedure('public.read_session_records(uuid[],uuid)');
  if f.oid is null then raise exception 'FAIL: read_session_records(uuid[],uuid) is missing'; end if;
  if not f.prosecdef then raise exception 'FAIL: read_session_records is not SECURITY DEFINER'; end if;
  if f.proowner <> owner.oid then
    raise exception 'FAIL: read_session_records is owned by %, not session_record_reader',
      f.proowner::regrole;
  end if;
  if (select rolbypassrls or rolsuper from pg_roles where oid = f.proowner) then
    raise exception 'FAIL: read_session_records owner bypasses RLS';
  end if;
  if f.proconfig is null or not ('search_path=""' = any (f.proconfig)) then
    raise exception 'FAIL: read_session_records does not set search_path = '''' (got %)', f.proconfig;
  end if;
  if f.provolatile <> 'v' then raise exception 'FAIL: read_session_records is not VOLATILE - it writes'; end if;
  if not has_function_privilege('authenticated', f.oid, 'EXECUTE') then
    raise exception 'FAIL: authenticated cannot execute read_session_records';
  end if;
  if has_function_privilege('anon', f.oid, 'EXECUTE')
     or has_function_privilege('service_role', f.oid, 'EXECUTE') then
    raise exception 'FAIL: anon or service_role can execute read_session_records';
  end if;

  -- the writer: invoker rights, pinned path, same callers
  select * into f from pg_proc
  where oid = to_regprocedure('public.upsert_session_record(uuid,uuid[],text,text)');
  if f.oid is null then raise exception 'FAIL: upsert_session_record is missing'; end if;
  if f.prosecdef then raise exception 'FAIL: upsert_session_record is SECURITY DEFINER'; end if;
  if f.proconfig is null or not ('search_path=""' = any (f.proconfig)) then
    raise exception 'FAIL: upsert_session_record does not set search_path = ''''';
  end if;
  if not has_function_privilege('authenticated', f.oid, 'EXECUTE')
     or has_function_privilege('anon', f.oid, 'EXECUTE')
     or has_function_privilege('service_role', f.oid, 'EXECUTE') then
    raise exception 'FAIL: upsert_session_record is executable by the wrong roles';
  end if;

  -- column privileges: the three private names are readable by the reader
  -- role and by nobody else; the five the write path needs stay readable.
  if has_table_privilege('authenticated', 'public.session_record', 'SELECT')
     or has_table_privilege('service_role', 'public.session_record', 'SELECT') then
    raise exception 'FAIL: a table-level SELECT on session_record survives';
  end if;
  foreach col in array array['private_note','needs_review_note','covered_topic_ids'] loop
    if has_column_privilege('authenticated', 'public.session_record', col, 'SELECT') then
      raise exception 'FAIL: authenticated can SELECT session_record.%', col;
    end if;
    if has_column_privilege('service_role', 'public.session_record', col, 'SELECT') then
      raise exception 'FAIL: service_role can SELECT session_record.%', col;
    end if;
    if has_column_privilege('anon', 'public.session_record', col, 'SELECT') then
      raise exception 'FAIL: anon can SELECT session_record.%', col;
    end if;
    if not has_column_privilege('session_record_reader', 'public.session_record', col, 'SELECT') then
      raise exception 'FAIL: session_record_reader cannot SELECT session_record.%', col;
    end if;
  end loop;
  foreach col in array array['session_id','tenant_id','created_at','updated_at','deleted_at'] loop
    if not has_column_privilege('authenticated', 'public.session_record', col, 'SELECT') then
      raise exception 'FAIL: authenticated lost SELECT on session_record.% (the write path needs it)', col;
    end if;
  end loop;
  if not has_table_privilege('authenticated', 'public.session_record', 'INSERT')
     or not has_table_privilege('authenticated', 'public.session_record', 'UPDATE') then
    raise exception 'FAIL: authenticated lost INSERT/UPDATE on session_record';
  end if;

  -- §5.2 extended to routines: the three names may leave the database as
  -- output columns of exactly one function, and only the reader and the
  -- writer may mention them at all. A view or function that surfaces a note
  -- any other way fails here, wherever it is introduced.
  select count(*) into n
  from pg_proc p
  cross join lateral unnest(p.proargnames, p.proargmodes) as a(name, mode)
  where p.pronamespace = 'public'::regnamespace
    and a.mode in ('o','t','b')
    and a.name in ('private_note','needs_review_note','covered_topic_ids')
    and p.oid <> to_regprocedure('public.read_session_records(uuid[],uuid)');
  if n <> 0 then
    raise exception 'FAIL: % private output column(s) on a function other than read_session_records', n;
  end if;

  select count(*) into n
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and p.prosrc ~ '(private_note|needs_review_note|covered_topic_ids)'
    and p.oid not in (to_regprocedure('public.read_session_records(uuid[],uuid)'),
                      to_regprocedure('public.upsert_session_record(uuid,uuid[],text,text)'));
  if n <> 0 then
    raise exception 'FAIL: % function(s) besides the reader/writer reference session_record''s private columns', n;
  end if;

  select count(*) into n
  from pg_views
  where schemaname = 'public'
    and definition ~ '(private_note|needs_review_note|covered_topic_ids)';
  if n <> 0 then
    raise exception 'FAIL: % view(s) reference session_record''s private columns', n;
  end if;

  if not exists (select 1 from pg_constraint
                 where conrelid = 'public.access_log'::regclass
                   and conname = 'access_log_instructor_actor_ck' and contype = 'c') then
    raise exception 'FAIL: access_log_instructor_actor_ck is missing';
  end if;

  raise notice 'PASS: reader is SECURITY DEFINER owned by a NOLOGIN NOBYPASSRLS role, search_path pinned; private columns readable only through it';
end $$;

-- ---------- #34: RLS applies to the reader's role itself ----------
-- Independent of the function: if the role ever stopped matching the tenant
-- policies (membership dropped, BYPASSRLS granted) this shows it directly.
set role session_record_reader;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
declare n int;
begin
  select count(*) into n from session_record where private_note like 'B %';
  if n <> 0 then raise exception 'FAIL: session_record_reader sees tenant B notes'; end if;
  select count(*) into n from session_record where private_note = 'A private note';
  if n <> 1 then raise exception 'FAIL: session_record_reader does not see tenant A''s own note'; end if;
  raise notice 'PASS: tenant RLS applies to session_record_reader itself';
end $$;
reset role;

-- ---------- #34: reads through the reader, as tenant A ----------
set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
declare n int; note text;
begin
  -- the direct door is shut...
  begin
    perform private_note from session_record;
    raise exception 'FAIL: authenticated read session_record.private_note directly';
  exception when insufficient_privilege then null;
  end;
  begin
    perform needs_review_note from session_record;
    raise exception 'FAIL: authenticated read session_record.needs_review_note directly';
  exception when insufficient_privilege then null;
  end;
  begin
    perform covered_topic_ids from session_record;
    raise exception 'FAIL: authenticated read session_record.covered_topic_ids directly';
  exception when insufficient_privilege then null;
  end;
  begin
    perform * from session_record;
    raise exception 'FAIL: select * on session_record succeeded';
  exception when insufficient_privilege then null;
  end;
  -- ...but the non-private columns still are
  select count(*) into n from session_record where session_id = 'a3000000-0000-4000-8000-000000000001';
  if n <> 1 then raise exception 'FAIL: session_id is no longer readable by its tenant'; end if;

  -- tenant A asking for A's and B's session gets A's only
  select count(*), max(x.private_note) into n, note
  from public.read_session_records(
    array['a3000000-0000-4000-8000-000000000001',
          'b3000000-0000-4000-8000-000000000001']::uuid[],
    '11111111-0000-4000-8000-000000000001') x;
  if n <> 1 or note is distinct from 'A private note' then
    raise exception 'FAIL: reader returned % row(s) / note %, expected tenant A''s one', n, note;
  end if;

  -- THE assertion: tenant B's record, asked for by primary key, is zero rows.
  -- Without it this change would be a hole with a log.
  select count(*) into n
  from public.read_session_records(
    array['b3000000-0000-4000-8000-000000000001']::uuid[],
    '11111111-0000-4000-8000-000000000002');
  if n <> 0 then
    raise exception 'FAIL: the reader returned % tenant B row(s) to tenant A', n;
  end if;

  select count(*) into n from public.read_session_records('{}'::uuid[], null);
  if n <> 0 then raise exception 'FAIL: reader returned rows for an empty id list'; end if;
  select count(*) into n from public.read_session_records(null, null);
  if n <> 0 then raise exception 'FAIL: reader returned rows for a null id list'; end if;

  raise notice 'PASS: private columns not directly readable; the reader returns tenant A''s record and zero rows for tenant B';
end $$;

-- support, impersonating tenant A (SDD §16.2): logged as support, by the engineer
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001","impersonated_by":"e0000000-0000-4000-8000-0000000000e1"}';
do $$
declare n int;
begin
  select count(*) into n from public.read_session_records(
    array['a3000000-0000-4000-8000-000000000001']::uuid[],
    '11111111-0000-4000-8000-000000000003');
  if n <> 1 then raise exception 'FAIL: impersonated read returned % rows, expected 1', n; end if;
end $$;

-- an impersonation claim that is not a uuid is refused, not misattributed
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001","impersonated_by":"somebody"}';
do $$
begin
  perform * from public.read_session_records(
    array['a3000000-0000-4000-8000-000000000001']::uuid[],
    '11111111-0000-4000-8000-000000000004');
  raise exception 'FAIL: reader accepted a non-uuid impersonated_by claim';
exception when sqlstate '28000' then null;
end $$;

-- no JWT subject: refused
set request.jwt.claims = '{}';
do $$
begin
  perform * from public.read_session_records(
    array['a3000000-0000-4000-8000-000000000001']::uuid[], null);
  raise exception 'FAIL: reader ran without an authenticated caller';
exception when sqlstate '28000' then null;
end $$;
reset role;

-- anon and service_role cannot call the reader or read the columns at all
set role anon;
do $$
begin
  perform * from public.read_session_records(array[]::uuid[], null);
  raise exception 'FAIL: anon executed read_session_records';
exception when insufficient_privilege then null;
end $$;
reset role;
set role service_role;
do $$
begin
  begin
    perform * from public.read_session_records(array[]::uuid[], null);
    raise exception 'FAIL: service_role executed read_session_records';
  exception when insufficient_privilege then null;
  end;
  begin
    perform private_note from session_record;
    raise exception 'FAIL: service_role read session_record.private_note directly (an unlogged support read)';
  exception when insufficient_privilege then null;
  end;
  raise notice 'PASS: anon and service_role can neither call the reader nor read the private columns';
end $$;
reset role;

-- ---------- #34: every disclosure is logged; nothing else is ----------
do $$
declare r record; n int;
begin
  select count(*) into n from access_log where request_id = '11111111-0000-4000-8000-000000000001';
  if n <> 1 then raise exception 'FAIL: reader wrote % log rows for one disclosed bride, expected 1', n; end if;
  select * into r from access_log where request_id = '11111111-0000-4000-8000-000000000001';
  if r.tenant_id <> 'a0000000-0000-4000-8000-000000000001'
     or r.actor_kind <> 'instructor'
     or r.actor_id is distinct from 'a0000000-0000-4000-8000-000000000001'
     or r.bride_id is distinct from 'a1000000-0000-4000-8000-000000000001'
     or r.action <> 'read' or r.resource <> 'session_record' then
    raise exception 'FAIL: reader log row is wrong: %', row_to_json(r);
  end if;

  -- nothing disclosed, nothing logged - and never a row naming tenant B
  select count(*) into n from access_log
   where request_id in ('11111111-0000-4000-8000-000000000002',
                        '11111111-0000-4000-8000-000000000004');
  if n <> 0 then raise exception 'FAIL: % log rows for reads that disclosed nothing', n; end if;
  select count(*) into n from access_log where tenant_id = 'b0000000-0000-4000-8000-000000000002';
  if n <> 0 then raise exception 'FAIL: tenant A''s reads wrote % log rows under tenant B', n; end if;

  select * into r from access_log where request_id = '11111111-0000-4000-8000-000000000003';
  if r.actor_kind is distinct from 'support'
     or r.actor_id is distinct from 'e0000000-0000-4000-8000-0000000000e1'
     or r.tenant_id <> 'a0000000-0000-4000-8000-000000000001' then
    raise exception 'FAIL: impersonated read not logged as support by the engineer: %', row_to_json(r);
  end if;

  raise notice 'PASS: one access_log row per disclosed bride, attributed from the JWT; none for empty or refused reads';
end $$;

-- The read and its log row cannot come apart: if the log insert fails, the
-- caller receives nothing. Forced with a trigger that rejects the insert.
create function pg_temp.reject_log34() returns trigger language plpgsql as
  $$ begin raise exception 'log rejected' using errcode = 'P0001'; end $$;
create trigger reject_log34 before insert on access_log
  for each row execute function pg_temp.reject_log34();
set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
declare n int := -1;
begin
  begin
    select count(*) into n from public.read_session_records(
      array['a3000000-0000-4000-8000-000000000001']::uuid[],
      '11111111-0000-4000-8000-000000000005');
    raise exception 'FAIL: reader returned % row(s) although its log insert failed', n;
  exception when sqlstate 'P0001' then
    if sqlerrm <> 'log rejected' then raise; end if;
  end;
  raise notice 'PASS: a failed log insert fails the read with it';
end $$;
reset role;
drop trigger reject_log34 on access_log;

-- ---------- #34: the write path works under the column revoke ----------
-- Two fresh tenant-A sessions without records, seeded as superuser.
insert into session (id, tenant_id, course_id, order_index, scheduled_at, status) values
  ('a3000000-0000-4000-8000-0000000000aa', 'a0000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-000000000001', 2, now() - interval '1 day', 'done'),
  ('a3000000-0000-4000-8000-0000000000ab', 'a0000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-000000000001', 3, now() - interval '1 day', 'done');

set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
declare r record; n int;
begin
  -- insert branch
  select * into r from public.upsert_session_record(
    'a3000000-0000-4000-8000-0000000000aa', array['a2000000-0000-4000-8000-0000000000ff']::uuid[],
    'first note', null);
  if r.session_id is distinct from 'a3000000-0000-4000-8000-0000000000aa' then
    raise exception 'FAIL: upsert (insert branch) returned %', row_to_json(r);
  end if;
  -- update branch, same key
  select * into r from public.upsert_session_record(
    'a3000000-0000-4000-8000-0000000000aa', null, 'second note', 'review this');
  select count(*) into n from session_record
   where session_id = 'a3000000-0000-4000-8000-0000000000aa'
     and tenant_id = 'a0000000-0000-4000-8000-000000000001';
  if n <> 1 then raise exception 'FAIL: upsert did not converge on one row (got %)', n; end if;

  -- plain UPDATE ... WHERE session_id (a PostgREST PATCH) still works
  update session_record set needs_review_note = 'review that'
   where session_id = 'a3000000-0000-4000-8000-0000000000aa';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: plain update of an own record touched % rows', n; end if;

  -- plain INSERT (a PostgREST POST, no upsert) still works
  insert into session_record (session_id, tenant_id, private_note)
  values ('a3000000-0000-4000-8000-0000000000ab', 'a0000000-0000-4000-8000-000000000001', 'posted');

  -- the shape PostgREST's .upsert() generates fails, by design: reading
  -- EXCLUDED.private_note needs the column SELECT that was revoked.
  begin
    insert into session_record (session_id, tenant_id, private_note)
    values ('a3000000-0000-4000-8000-0000000000ab', 'a0000000-0000-4000-8000-000000000001', 'merged')
    on conflict (session_id) do update set private_note = excluded.private_note;
    raise exception 'FAIL: ON CONFLICT ... EXCLUDED.private_note succeeded - the column revoke has regressed';
  exception when insufficient_privilege then null;
  end;

  -- another tenant's session cannot take a record
  begin
    perform * from public.upsert_session_record(
      'b3000000-0000-4000-8000-000000000001', null, 'injected', null);
    raise exception 'FAIL: upsert_session_record wrote against tenant B''s session';
  exception when sqlstate 'P0002' then null;
  end;

  -- read back through the reader: the writes landed as written
  select count(*) into n from public.read_session_records(
    array['a3000000-0000-4000-8000-0000000000aa','a3000000-0000-4000-8000-0000000000ab']::uuid[],
    '11111111-0000-4000-8000-000000000006') x
  where (x.session_id = 'a3000000-0000-4000-8000-0000000000aa'
         and x.private_note = 'second note' and x.needs_review_note = 'review that'
         and x.covered_topic_ids = '{}'::uuid[])
     or (x.session_id = 'a3000000-0000-4000-8000-0000000000ab' and x.private_note = 'posted');
  if n <> 2 then raise exception 'FAIL: written records did not read back as written (% of 2)', n; end if;

  raise notice 'PASS: writes work under the column revoke - upsert function (both branches), PATCH, POST; merge-duplicates upsert refused';
end $$;

set request.jwt.claims = '{}';
do $$
begin
  perform * from public.upsert_session_record(
    'a3000000-0000-4000-8000-0000000000aa', null, 'nobody', null);
  raise exception 'FAIL: upsert ran without an authenticated caller';
exception when sqlstate '28000' then null;
end $$;
reset role;

do $$
declare n int;
begin
  select count(*) into n from session_record
   where session_id = 'b3000000-0000-4000-8000-000000000001'
     and (private_note <> 'B private note' or tenant_id <> 'b0000000-0000-4000-8000-000000000002');
  if n <> 0 then raise exception 'FAIL: tenant B''s record was altered by tenant A'; end if;
  select count(*) into n from access_log where request_id = '11111111-0000-4000-8000-000000000006';
  if n <> 1 then raise exception 'FAIL: the read-back of two records for one bride logged % rows, expected 1', n; end if;
end $$;

-- ---------- #34: a record's tenant must be its session's tenant ----------
-- Foreign-key checks ignore RLS; before the composite FK, tenant A could
-- insert a record under her own tenant_id onto tenant B's session id.
insert into session (id, tenant_id, course_id, order_index, scheduled_at, status) values
  ('b3000000-0000-4000-8000-0000000000bb', 'b0000000-0000-4000-8000-000000000002',
   'b2000000-0000-4000-8000-000000000001', 2, now() + interval '9 days', 'planned');
set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
begin
  begin
    insert into session_record (session_id, tenant_id, private_note)
    values ('b3000000-0000-4000-8000-0000000000bb', 'a0000000-0000-4000-8000-000000000001', 'squatting');
    raise exception 'FAIL: tenant A attached a record to tenant B''s session';
  exception when foreign_key_violation then null;
  end;
  raise notice 'PASS: session_record cannot hang off another tenant''s session (composite FK)';
end $$;
reset role;

-- ---------- #34: access_log CHECK, both branches ----------
set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
begin
  -- instructor branch: the actor must be the tenant
  insert into access_log (tenant_id, actor_kind, actor_id, action, resource)
  values (auth.uid(), 'instructor', auth.uid(), 'read', 'bride');
  begin
    insert into access_log (tenant_id, actor_kind, actor_id, action, resource)
    values (auth.uid(), 'instructor', 'e0000000-0000-4000-8000-0000000000e1', 'read', 'bride');
    raise exception 'FAIL: an instructor row attributed to someone other than the tenant was accepted';
  exception when check_violation then null;
  end;
  begin
    insert into access_log (tenant_id, actor_kind, actor_id, action, resource)
    values (auth.uid(), 'instructor', null, 'read', 'bride');
    raise exception 'FAIL: an instructor row attributed to nobody was accepted';
  exception when check_violation then null;
  end;
  -- non-instructor branch: the actor differs from the tenant, by design
  insert into access_log (tenant_id, actor_kind, actor_id, action, resource)
  values (auth.uid(), 'support', 'e0000000-0000-4000-8000-0000000000e1', 'read', 'session_record');

  raise notice 'PASS: access_log CHECK - instructor rows must name the tenant; support rows may name the engineer';
end $$;
reset role;
-- =============================================================
-- END #31 / #34
-- =============================================================

-- =============================================================
-- BEGIN #37 — portal path objects: portal_bride_view, portal_rate_limit
-- Requires migration 0007_portal_bride_view_and_rate_limit.sql.
-- =============================================================
-- Seeded as superuser. Tokens are fake; only their sha256 is stored, exactly
-- as issuance will do it (ADR-0005). Every bride carries the fields the view
-- must NOT expose, so a widened view would have something to leak.
insert into bride (id, tenant_id, first_name, last_name, phone, groom_name, referral_source,
                   wedding_date, status, portal_token_hash, portal_token_issued_at, portal_expires_at) values
  -- A, live link
  ('a1000000-0000-4000-8000-000000000371', 'a0000000-0000-4000-8000-000000000001',
   'Live', 'Levi', '+972500000371', 'Groom A', 'friend', current_date + 40, 'active',
   sha256('tok-37-live'), now() - interval '1 day', now() + interval '54 days'),
  -- A, expired link
  ('a1000000-0000-4000-8000-000000000372', 'a0000000-0000-4000-8000-000000000001',
   'Expired', 'Levi', '+972500000372', 'Groom B', 'friend', current_date - 30, 'completed',
   sha256('tok-37-expired'), now() - interval '90 days', now() - interval '1 second'),
  -- A, soft-deleted bride whose link would otherwise be live
  ('a1000000-0000-4000-8000-000000000373', 'a0000000-0000-4000-8000-000000000001',
   'Deleted', 'Levi', '+972500000373', 'Groom C', 'friend', current_date + 40, 'cancelled',
   sha256('tok-37-deleted'), now() - interval '1 day', now() + interval '54 days'),
  -- A, link with no expiry set (fails closed)
  ('a1000000-0000-4000-8000-000000000374', 'a0000000-0000-4000-8000-000000000001',
   'NoExpiry', 'Levi', '+972500000374', 'Groom D', 'friend', null, 'active',
   sha256('tok-37-noexpiry'), now() - interval '1 day', null),
  -- B, live link — a different tenant
  ('b1000000-0000-4000-8000-000000000371', 'b0000000-0000-4000-8000-000000000002',
   'OtherLive', 'Cohen', '+972500000375', 'Groom E', 'ad', current_date + 40, 'active',
   sha256('tok-37-b-live'), now() - interval '1 day', now() + interval '54 days');
update bride set deleted_at = now() where id = 'a1000000-0000-4000-8000-000000000373';
-- the earlier fixtures (Noa, Rivka, the risk tiers) carry no token at all

-- ---------- shape: the column list is the contract ----------
do $$
declare cols text; n int; opts text[];
begin
  select string_agg(column_name, ',' order by ordinal_position) into cols
  from information_schema.columns
  where table_schema = 'public' and table_name = 'portal_bride_view';
  if cols is distinct from 'id,tenant_id,portal_expires_at,portal_token_hash,first_name' then
    raise exception 'FAIL: portal_bride_view surface changed -> %', cols;
  end if;

  select c.reloptions into opts from pg_class c
  where c.oid = 'public.portal_bride_view'::regclass;
  if not coalesce('security_invoker=on' = any(opts) or 'security_invoker=true' = any(opts), false) then
    raise exception 'FAIL: portal_bride_view does not declare security_invoker = on (%)', opts;
  end if;

  -- structurally separate, not filtered: the view reads `bride` and nothing else
  select string_agg(distinct table_name, ',') into cols
  from information_schema.view_table_usage
  where view_schema = 'public' and view_name = 'portal_bride_view';
  if cols is distinct from 'bride' then
    raise exception 'FAIL: portal_bride_view reads from % (expected bride only)', cols;
  end if;

  -- no private field name on either new object
  select count(*) into n
  from information_schema.columns
  where table_schema = 'public'
    and table_name in ('portal_bride_view', 'portal_rate_limit')
    and column_name in ('private_note','needs_review_note','covered_topic_ids');
  if n <> 0 then raise exception 'FAIL: a private field is reachable from a #37 object'; end if;

  -- and the global rule still holds with the new objects in place
  select count(distinct table_name) into n
  from information_schema.columns
  where table_schema = 'public'
    and column_name in ('private_note','needs_review_note','covered_topic_ids');
  if n <> 1 then
    raise exception 'FAIL: private fields are exposed by % relations, expected 1', n;
  end if;

  -- the rate-limit key is a prefix of the HASH; no column may hold token material
  select string_agg(column_name, ',' order by column_name) into cols
  from information_schema.columns
  where table_schema = 'public' and table_name = 'portal_rate_limit'
    and column_name like '%token%';
  if cols is distinct from 'token_hash_prefix' then
    raise exception 'FAIL: portal_rate_limit token columns are % (expected token_hash_prefix only)', cols;
  end if;

  -- not a per-bride IP access log: the whole column list is pinned, so a raw
  -- IP, a timestamp beyond the window, or a surrogate id cannot creep back in
  -- — each of those would let the IP row and the prefix row of one request
  -- be joined (security review of #37).
  select string_agg(column_name || ':' || data_type, ',' order by ordinal_position) into cols
  from information_schema.columns
  where table_schema = 'public' and table_name = 'portal_rate_limit';
  if cols is distinct from
     'client_ip_hmac:bytea,token_hash_prefix:bytea,window_start:timestamp with time zone,window_seconds:integer,hits:integer' then
    raise exception 'FAIL: portal_rate_limit columns changed -> %', cols;
  end if;
  if exists (select 1 from pg_depend d join pg_class s on s.oid = d.objid
             where s.relkind = 'S' and d.refobjid = 'public.portal_rate_limit'::regclass) then
    raise exception 'FAIL: portal_rate_limit owns a sequence (a surrogate id is a join key)';
  end if;

  if not (select relrowsecurity from pg_class where oid = 'public.portal_rate_limit'::regclass) then
    raise exception 'FAIL: portal_rate_limit does not have RLS enabled';
  end if;

  raise notice 'PASS: portal_bride_view exposes exactly 5 columns, reads only bride; no private field reachable from #37 objects';
end $$;

-- ---------- grants: explicit, minimal, nothing for the browser roles ----------
do $$
declare r text;
begin
  -- Since portal_database_login (#53): the view is read by portal_owner (inside the portal_*
  -- functions) and the counter is reached through portal_rate_limit_hit,
  -- executable by portal_reader. service_role holds nothing here any more.
  if not has_table_privilege('portal_owner', 'public.portal_bride_view', 'select') then
    raise exception 'FAIL: portal_owner cannot select portal_bride_view';
  end if;
  if not has_function_privilege('portal_reader', 'public.portal_rate_limit_hit(bytea,bytea,integer)', 'execute') then
    raise exception 'FAIL: portal_reader cannot execute portal_rate_limit_hit';
  end if;

  foreach r in array array['anon', 'authenticated', 'service_role', 'portal_reader'] loop
    if r <> 'portal_reader' and has_function_privilege(r, 'public.portal_rate_limit_hit(bytea,bytea,integer)', 'execute') then
      raise exception 'FAIL: % can execute portal_rate_limit_hit', r;
    end if;
    if has_table_privilege(r, 'public.portal_bride_view', 'select') then
      raise exception 'FAIL: % can select portal_bride_view', r;
    end if;
    if has_table_privilege(r, 'public.portal_rate_limit', 'select,insert,update,delete') then
      raise exception 'FAIL: % has privileges on portal_rate_limit', r;
    end if;
    if has_function_privilege(r, 'public.portal_rate_limit_prune()', 'execute') then
      raise exception 'FAIL: % can execute portal_rate_limit_prune', r;
    end if;
  end loop;

  foreach r in array array['anon', 'authenticated'] loop
    if has_table_privilege(r, 'public.portal_bride_view', 'select') then
      raise exception 'FAIL: % can select portal_bride_view', r;
    end if;
    if has_table_privilege(r, 'public.portal_rate_limit', 'select,insert,update,delete') then
      raise exception 'FAIL: % has privileges on portal_rate_limit', r;
    end if;
    if has_function_privilege(r, 'public.portal_rate_limit_hit(bytea,bytea,integer)', 'execute') then
      raise exception 'FAIL: % can execute portal_rate_limit_hit', r;
    end if;
    if has_function_privilege(r, 'public.portal_rate_limit_prune()', 'execute') then
      raise exception 'FAIL: % can execute portal_rate_limit_prune', r;
    end if;
  end loop;

  if exists (select 1 from pg_class c, aclexplode(c.relacl) a
             where c.oid in ('public.portal_bride_view'::regclass, 'public.portal_rate_limit'::regclass)
               and a.grantee = 0) then
    raise exception 'FAIL: a #37 relation is granted to PUBLIC';
  end if;
  if exists (select 1 from pg_proc p, aclexplode(p.proacl) a
             where p.oid in ('public.portal_rate_limit_hit(bytea,bytea,integer)'::regprocedure,
                             'public.portal_rate_limit_prune()'::regprocedure)
               and a.grantee = 0) then
    raise exception 'FAIL: a #37 function is executable by PUBLIC';
  end if;

  raise notice 'PASS: #37 objects are reachable by portal_owner / portal_reader only (portal_database_login)';
end $$;

-- ---------- browser roles are refused outright ----------
set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
begin
  begin
    perform 1 from portal_bride_view;
    raise exception 'FAIL: authenticated read portal_bride_view';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from portal_rate_limit;
    raise exception 'FAIL: authenticated read portal_rate_limit';
  exception when insufficient_privilege then null;
  end;
  begin
    perform * from portal_rate_limit_hit(sha256('ip:203.0.113.9'), null, 60);
    raise exception 'FAIL: authenticated executed portal_rate_limit_hit';
  exception when insufficient_privilege then null;
  end;
end $$;
reset role;
set role anon;
do $$
begin
  begin
    perform 1 from portal_bride_view;
    raise exception 'FAIL: anon read portal_bride_view';
  exception when insufficient_privilege then null;
  end;
  begin
    perform * from portal_rate_limit_hit(sha256('ip:203.0.113.9'), null, 60);
    raise exception 'FAIL: anon executed portal_rate_limit_hit';
  exception when insufficient_privilege then null;
  end;
  raise notice 'PASS: anon and authenticated are refused every #37 object';
end $$;
reset role;

-- ---------- token resolution, as portal_owner ----------
-- Since portal_database_login (#53) the view's only reader is portal_owner, inside the
-- portal_* functions; this block reads it directly as that role to pin what
-- the view itself does. The functions are asserted in the #53 section.
set role portal_owner;
set request.jwt.claims = '{}';
do $$
declare r record; n int;
begin
  -- the one lookup lib/data/portal.ts performs: equality on the hash
  select * into r from portal_bride_view where portal_token_hash = sha256('tok-37-live');
  if r.id is distinct from 'a1000000-0000-4000-8000-000000000371'::uuid
     or r.tenant_id is distinct from 'a0000000-0000-4000-8000-000000000001'::uuid
     or r.first_name is distinct from 'Live'
     or r.portal_expires_at is null then
    raise exception 'FAIL: live token did not resolve to its bride (%)', r;
  end if;

  select count(*) into n from portal_bride_view where portal_token_hash = sha256('tok-37-expired');
  if n <> 0 then raise exception 'FAIL: an expired link resolved'; end if;
  select count(*) into n from portal_bride_view where portal_token_hash = sha256('tok-37-deleted');
  if n <> 0 then raise exception 'FAIL: a soft-deleted bride''s link resolved'; end if;
  select count(*) into n from portal_bride_view where portal_token_hash = sha256('tok-37-noexpiry');
  if n <> 0 then raise exception 'FAIL: a link with no expiry resolved'; end if;
  select count(*) into n from portal_bride_view where portal_token_hash = sha256('not-a-token');
  if n <> 0 then raise exception 'FAIL: an unknown token resolved'; end if;

  -- The honest half: this view is NOT isolation. Without the hash predicate
  -- its reader sees every tenant's resolvable brides (portal_owner's policy
  -- on bride is deliberately not tenant-scoped). This assertion pins that, so
  -- nobody reads the view as a tenant boundary — the boundary is the fixed
  -- predicate inside portal_resolve_token / portal_sessions (portal_database_login), and
  -- portal_owner being reachable only through them.
  select count(*) into n from portal_bride_view;
  if n <> 2 then
    raise exception 'FAIL: unfiltered portal_bride_view returned % rows, expected 2 (A live + B live)', n;
  end if;

  -- #53 flipped this pin. schema.bootstrap.sql models Supabase's default
  -- privileges (#31), under which service_role held table-level SELECT on
  -- `bride` and could read bride.phone past RLS (BYPASSRLS). portal_database_login revokes it:
  -- neither service_role nor either portal role can read bride.phone, and
  -- 0007's column grant is now the complete set the view needs, held by
  -- portal_owner.
  if has_table_privilege('service_role', 'public.bride', 'SELECT')
     or has_column_privilege('service_role', 'public.bride', 'phone', 'SELECT') then
    raise exception 'FAIL: service_role can read bride.phone (portal_database_login revokes it, #53)';
  end if;
  if has_table_privilege('portal_owner', 'public.bride', 'SELECT')
     or has_column_privilege('portal_owner', 'public.bride', 'phone', 'SELECT')
     or has_column_privilege('portal_reader', 'public.bride', 'phone', 'SELECT') then
    raise exception 'FAIL: a portal role can read bride.phone';
  end if;
  begin
    perform phone from bride;
    raise exception 'FAIL: portal_owner read bride.phone';
  exception when insufficient_privilege then null;
  end;
  -- session_record's private columns are refused to service_role by 0006 and
  -- asserted in the #31 / #34 section; nothing in 0007 touches session_record.

  raise notice 'PASS: portal_bride_view resolves live tokens only; column-narrowed, explicitly not tenant-isolated';
end $$;

-- ---------- rate-limit counter, as portal_reader ----------
-- Since portal_database_login (#53) the counter is reached only through
-- portal_rate_limit_hit (SECURITY DEFINER, owned by portal_owner), which
-- portal_reader — the portal's login — may execute.
reset role;
set role portal_reader;
-- Clock-independent by construction: everything below runs in one DO block,
-- i.e. one transaction, and portal_rate_limit_hit() takes its window from
-- now() — the transaction start — so every hit here lands in the same window
-- for each window length, however close to a boundary the suite happens to
-- run. sha256('ip:...') stands in for the HMAC portal.ts computes; the table
-- only needs 32 opaque bytes.
do $$
declare r record; i int;
begin
  for i in 1..3 loop
    select * into r from portal_rate_limit_hit(sha256('ip:203.0.113.7'), '\xdeadbeefdeadbeef'::bytea, 3600);
  end loop;
  if r.ip_hits <> 3 or r.token_hash_prefix_hits <> 3 then
    raise exception 'FAIL: after 3 hits got ip=% prefix=%', r.ip_hits, r.token_hash_prefix_hits;
  end if;
  if r.window_ends_at <= now() or r.window_ends_at > now() + interval '3600 seconds' then
    raise exception 'FAIL: window_ends_at % is not inside the current window', r.window_ends_at;
  end if;

  -- buckets are independent
  select * into r from portal_rate_limit_hit(sha256('ip:203.0.113.7'), '\xcafebabecafebabe'::bytea, 3600);
  if r.ip_hits <> 4 or r.token_hash_prefix_hits <> 1 then
    raise exception 'FAIL: independent buckets got ip=% prefix=%', r.ip_hits, r.token_hash_prefix_hits;
  end if;

  -- a NULL bucket is not counted and writes nothing
  select * into r from portal_rate_limit_hit(null, '\xcafebabecafebabe'::bytea, 3600);
  if r.ip_hits is not null or r.token_hash_prefix_hits <> 2 then
    raise exception 'FAIL: prefix-only hit got ip=% prefix=%', r.ip_hits, r.token_hash_prefix_hits;
  end if;

  -- a different window length is a different counter
  select * into r from portal_rate_limit_hit(sha256('ip:203.0.113.7'), null, 60);
  if r.ip_hits <> 1 then raise exception 'FAIL: 60s window shared the 3600s counter (%)', r.ip_hits; end if;

  begin
    perform * from portal_rate_limit_hit(null, null, 60);
    raise exception 'FAIL: a hit with no bucket key was accepted';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform * from portal_rate_limit_hit(sha256('ip:203.0.113.7'), null, 0);
    raise exception 'FAIL: a zero-length window was accepted';
  exception when sqlstate '22023' then null;
  end;

  -- the prefix is exactly 8 bytes: shorter or longer would split one link's
  -- count across buckets, and a full sha256 is the lookup key, not a bucket
  begin
    perform * from portal_rate_limit_hit(null, '\xdeadbeef'::bytea, 60);
    raise exception 'FAIL: a 4-byte prefix was accepted';
  exception when check_violation then null;
  end;
  begin
    perform * from portal_rate_limit_hit(null, sha256('tok-37-live'), 60);
    raise exception 'FAIL: a 32-byte hash was accepted as a prefix';
  exception when check_violation then null;
  end;
  -- the IP key must be a 32-byte HMAC: a raw IP's text or bytes is refused
  begin
    perform * from portal_rate_limit_hit(convert_to('203.0.113.7', 'UTF8'), null, 60);
    raise exception 'FAIL: a raw IP was accepted as client_ip_hmac';
  exception when check_violation then null;
  end;
  -- portal_reader cannot write the table except through the function (portal_database_login)
  begin
    insert into portal_rate_limit (client_ip_hmac, window_start, window_seconds)
    values (sha256('ip:203.0.113.8'), now(), 60);
    raise exception 'FAIL: portal_reader wrote portal_rate_limit directly';
  exception when insufficient_privilege then null;
  end;

  raise notice 'PASS: portal_rate_limit_hit counts per IP-HMAC and per hash prefix in fixed windows';
end $$;
reset role;
-- a row cannot key on both at once (the table's own CHECK, as its owner)
do $$
begin
  insert into portal_rate_limit (client_ip_hmac, token_hash_prefix, window_start, window_seconds)
  values (sha256('ip:203.0.113.8'), '\xdeadbeefdeadbeef'::bytea, now(), 60);
  raise exception 'FAIL: a row keyed on both ip and prefix was accepted';
exception when check_violation then null;
end $$;

-- ---------- prune removes ended windows only ----------
-- Clock-independent: the expected count is computed in the same transaction
-- as the prune, against the same now(), so a window that happened to end
-- since the block above simply counts as ended on both sides.
insert into portal_rate_limit (client_ip_hmac, window_start, window_seconds, hits)
values (sha256('ip:198.51.100.1'), now() - interval '2 hours', 3600, 9);
-- Since portal_database_login (#53) prune is executable by its owner only — the migration
-- role, which is what the pg_cron job runs as (`postgres` on Supabase).
select format('set role %I', proowner::regrole)
from pg_proc where oid = 'public.portal_rate_limit_prune()'::regprocedure
\gexec
do $$
declare n int; want int; before int;
begin
  select count(*) filter (where window_start + make_interval(secs => window_seconds) <= now()),
         count(*)
    into want, before
  from portal_rate_limit;
  if want < 1 then raise exception 'FAIL: prune fixture is not an ended window'; end if;

  select portal_rate_limit_prune() into n;
  if n <> want then raise exception 'FAIL: prune deleted % rows, expected %', n, want; end if;

  if exists (select 1 from portal_rate_limit where client_ip_hmac = sha256('ip:198.51.100.1')) then
    raise exception 'FAIL: prune left the ended window behind';
  end if;
  select count(*) into n from portal_rate_limit;
  if n <> before - want then
    raise exception 'FAIL: prune removed live windows (% left, expected %)', n, before - want;
  end if;
  raise notice 'PASS: portal_rate_limit_prune deletes ended windows and keeps current ones';
end $$;
reset role;

-- ---------- concurrency: no lost increments ----------
-- Four real backends, as portal_reader (#53), each committing 250 separate
-- autocommit calls against the same two counters, interleaved so that every
-- round has four calls in flight at once. dblink lives in a scratch schema
-- that is dropped afterwards, so it never looks like part of the schema.
-- Requires the dblink contrib module (shipped in the postgres:16 image CI
-- uses) and a superuser running the suite, which the harness already is.
--
-- Clock-independent: these are 1000 separate transactions, so a run that
-- straddles a UTC-midnight boundary legitimately splits each bucket across
-- two windows. The assertion is therefore on the total over windows (no
-- increment lost) and on at most two rows per bucket (one per window — the
-- unique index makes a duplicate within a window impossible anyway).
create schema test37;
create extension dblink schema test37;
do $$
declare
  conninfo text := format('dbname=%s user=%s port=%s host=%s',
                          current_database(), current_user, current_setting('port'),
                          split_part(current_setting('unix_socket_directories'), ',', 1));
  q text := 'select ip_hits, token_hash_prefix_hits from public.portal_rate_limit_hit('
         || 'sha256(''ip:192.0.2.37''), ''\x3737373737373737''::bytea, 86400)';
  c int; i int; r record;
begin
  for c in 1..4 loop
    perform test37.dblink_connect('c37_' || c, conninfo);
    perform test37.dblink_exec('c37_' || c, 'set role portal_reader');
  end loop;
  for i in 1..250 loop
    for c in 1..4 loop
      perform test37.dblink_send_query('c37_' || c, q);
    end loop;
    for c in 1..4 loop
      perform * from test37.dblink_get_result('c37_' || c) as t(a int, b int);
      perform * from test37.dblink_get_result('c37_' || c) as t(a int, b int);  -- terminating empty set
    end loop;
  end loop;
  for c in 1..4 loop
    perform test37.dblink_disconnect('c37_' || c);
  end loop;

  select
    sum(hits)  filter (where client_ip_hmac = sha256('ip:192.0.2.37'))          as ip,
    count(*)   filter (where client_ip_hmac = sha256('ip:192.0.2.37'))          as ip_rows,
    sum(hits)  filter (where token_hash_prefix = '\x3737373737373737'::bytea)   as pref,
    count(*)   filter (where token_hash_prefix = '\x3737373737373737'::bytea)   as pref_rows
  into r from portal_rate_limit where window_seconds = 86400;
  if r.ip is distinct from 1000 or r.pref is distinct from 1000
     or r.ip_rows not between 1 and 2 or r.pref_rows not between 1 and 2 then
    raise exception 'FAIL: concurrent hits: ip=% (% rows) prefix=% (% rows); expected 1000 each in 1-2 windows',
      r.ip, r.ip_rows, r.pref, r.pref_rows;
  end if;
  raise notice 'PASS: 4 backends x 250 concurrent hits counted exactly 1000 per bucket';
end $$;
drop schema test37 cascade;
-- =============================================================
-- END #37
-- =============================================================

-- =============================================================
-- BEGIN #11 — curriculum templates: reorder, duplicate, archive
-- Requires migration 0008_curriculum_rpcs.sql.
-- =============================================================
-- Seeded as superuser. Ids: 11…a* tenant A, 11…b* tenant B.
reset role;
reset request.jwt.claims;
insert into curriculum (id, tenant_id, name, description, default_session_count, default_price) values
  ('11000000-0000-4000-8000-0000000000a1', 'a0000000-0000-4000-8000-000000000001', 'A template', 'desc', 4, 1200.50),
  ('11000000-0000-4000-8000-0000000000b1', 'b0000000-0000-4000-8000-000000000002', 'B template', null, 2, null);
insert into curriculum_topic (id, tenant_id, curriculum_id, order_index, title, description, estimated_minutes, deleted_at) values
  ('11100000-0000-4000-8000-0000000000a1', 'a0000000-0000-4000-8000-000000000001', '11000000-0000-4000-8000-0000000000a1', 1, 'A1', 'd1', 45, null),
  ('11100000-0000-4000-8000-0000000000a2', 'a0000000-0000-4000-8000-000000000001', '11000000-0000-4000-8000-0000000000a1', 2, 'A2', null, null, null),
  -- soft-deleted, sitting between live topics: it still occupies position 3
  ('11100000-0000-4000-8000-0000000000af', 'a0000000-0000-4000-8000-000000000001', '11000000-0000-4000-8000-0000000000a1', 3, 'A gone', null, null, now()),
  ('11100000-0000-4000-8000-0000000000a3', 'a0000000-0000-4000-8000-000000000001', '11000000-0000-4000-8000-0000000000a1', 4, 'A3', null, 30, null),
  ('11100000-0000-4000-8000-0000000000b1', 'b0000000-0000-4000-8000-000000000002', '11000000-0000-4000-8000-0000000000b1', 1, 'B1', null, null, null),
  ('11100000-0000-4000-8000-0000000000b2', 'b0000000-0000-4000-8000-000000000002', '11000000-0000-4000-8000-0000000000b1', 2, 'B2', null, null, null);
insert into course (id, tenant_id, bride_id, curriculum_id, curriculum_snapshot, status) values
  ('11200000-0000-4000-8000-0000000000a1', 'a0000000-0000-4000-8000-000000000001',
   'a1000000-0000-4000-8000-000000000001', '11000000-0000-4000-8000-0000000000a1',
   '{"topics":[{"title":"A1"}]}', 'draft');

-- Everything a tenant's curricula consist of, to the byte (updated_at too).
create schema test11;
grant usage on schema test11 to authenticated;
create function test11.fingerprint(cur uuid) returns text language sql as $$
  select (select c::text from public.curriculum c where c.id = cur) || E'\n' ||
         (select string_agg(t::text, E'\n' order by t.id)
            from public.curriculum_topic t where t.curriculum_id = cur)
$$;
create function test11.live_order(cur uuid) returns text language sql as $$
  select string_agg(title, ',' order by order_index)
    from public.curriculum_topic where curriculum_id = cur and deleted_at is null
$$;
grant execute on all functions in schema test11 to authenticated;
create table test11.before as
  select 'b' as what, test11.fingerprint('11000000-0000-4000-8000-0000000000b1') as v
  union all
  select 'course', c::text from course c where id = '11200000-0000-4000-8000-0000000000a1';
-- Two null fingerprints would compare equal: a baseline must exist.
alter table test11.before alter column v set not null;
grant select, insert on test11.before to authenticated;

-- ---------- shape and grants ----------
do $$
declare r record; n int := 0;
begin
  for r in
    select p.oid, p.oid::regprocedure as fn, p.prosecdef, p.proconfig, p.prosrc
      from pg_proc p
     where p.pronamespace = 'public'::regnamespace
       and p.proname in ('list_curricula','get_curriculum','create_curriculum','add_curriculum_topic',
                         'update_curriculum_topic','reorder_curriculum_topics','duplicate_curriculum','archive_curriculum')
  loop
    n := n + 1;
    if r.prosecdef then raise exception 'FAIL: % is SECURITY DEFINER', r.fn; end if;
    if r.proconfig is null or not ('search_path=pg_catalog, pg_temp' = any (r.proconfig)) then
      raise exception 'FAIL: % search_path is %', r.fn, r.proconfig;
    end if;
    if not has_function_privilege('authenticated', r.oid, 'EXECUTE') then
      raise exception 'FAIL: authenticated cannot execute %', r.fn;
    end if;
    if has_function_privilege('anon', r.oid, 'EXECUTE')
       or has_function_privilege('service_role', r.oid, 'EXECUTE') then
      raise exception 'FAIL: anon or service_role can execute %', r.fn;
    end if;
    -- lib/data/ calls these unlogged (subjects "none"), which is only right
    -- while they touch nothing but templates. search_path resolves no name in
    -- `public`, so a relation must be written public.<name>; quoting it or
    -- building the statement as text would hide it from that match.
    if r.prosrc ~ '"' or r.prosrc ~* '\mexecute\M' or r.prosrc ~* '_to_xml' then
      raise exception 'FAIL: % uses a quoted identifier or dynamic SQL', r.fn;
    end if;
    if exists (select 1 from regexp_matches(r.prosrc, '\mpublic\s*\.\s*(\w+)', 'gi') m
                where lower(m[1]) not in ('curriculum', 'curriculum_topic')) then
      raise exception 'FAIL: % reaches a relation other than curriculum/curriculum_topic', r.fn;
    end if;
  end loop;
  if n <> 8 then raise exception 'FAIL: found % curriculum functions, expected 8', n; end if;

  -- the constraint reorder depends on, as SDD §3.3 states it
  if not exists (select 1 from pg_constraint where conname = 'curriculum_topic_order_uniq'
                   and condeferrable and condeferred) then
    raise exception 'FAIL: curriculum_topic_order_uniq is not deferrable initially deferred';
  end if;
  -- one FK from topic to curriculum: two would make PostgREST embeds ambiguous
  select count(*) into n from pg_constraint
   where conrelid = 'public.curriculum_topic'::regclass and contype = 'f'
     and confrelid = 'public.curriculum'::regclass;
  if n <> 1 then raise exception 'FAIL: % FKs from curriculum_topic to curriculum, expected 1', n; end if;
  raise notice 'PASS: #11 functions are invoker, pinned, authenticated-only, and touch only templates';
end $$;

-- ---------- callers who may not execute, and a caller with no identity ----------
set role anon;
do $$ begin
  perform public.list_curricula(true);
  raise exception 'FAIL: anon executed list_curricula';
exception when insufficient_privilege then null; end $$;
reset role;
set role service_role;
do $$ begin
  perform public.archive_curriculum('11000000-0000-4000-8000-0000000000a1');
  raise exception 'FAIL: service_role executed archive_curriculum';
exception when insufficient_privilege then null; end $$;
reset role;
set role authenticated;
set request.jwt.claims = '{}';
do $$
declare q text; st text;
begin
  foreach q in array array[
    $q$select create_curriculum('x')$q$,
    $q$select add_curriculum_topic('11000000-0000-4000-8000-0000000000a1', 'x')$q$,
    $q$select update_curriculum_topic('11100000-0000-4000-8000-0000000000a1', 'x', null, null)$q$,
    $q$select reorder_curriculum_topics('11000000-0000-4000-8000-0000000000a1', '{}')$q$,
    $q$select duplicate_curriculum('11000000-0000-4000-8000-0000000000a1', 'x')$q$,
    $q$select archive_curriculum('11000000-0000-4000-8000-0000000000a1')$q$]
  loop
    st := null;
    begin execute q; exception when others then st := sqlstate; end;
    if st is distinct from '28000' then raise exception 'FAIL: no JWT: % gave %', q, st; end if;
  end loop;
  if exists (select 1 from list_curricula(true))
     or get_curriculum('11000000-0000-4000-8000-0000000000a1') is not null then
    raise exception 'FAIL: a caller with no identity read a curriculum';
  end if;
end $$;

-- ---------- reorder, as tenant A ----------
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
-- autocommit: a genuine duplicate would fail at this statement's own commit
select reorder_curriculum_topics('11000000-0000-4000-8000-0000000000a1', array[
  '11100000-0000-4000-8000-0000000000a3', '11100000-0000-4000-8000-0000000000a1',
  '11100000-0000-4000-8000-0000000000a2']::uuid[]);
do $$
declare txt text; ids uuid[]; bad uuid[]; st text;
begin
  select string_agg(title || order_index, ',' order by order_index) into txt
    from curriculum_topic where curriculum_id = '11000000-0000-4000-8000-0000000000a1';
  if txt is distinct from 'A31,A12,A23,A gone4' then raise exception 'FAIL: order after reorder is %', txt; end if;

  -- lists that are not exactly the live topics, each once
  foreach txt in array array[
    '{11100000-0000-4000-8000-0000000000a1,11100000-0000-4000-8000-0000000000a1,11100000-0000-4000-8000-0000000000a2}',
    '{11100000-0000-4000-8000-0000000000a1,11100000-0000-4000-8000-0000000000a2}',
    '{11100000-0000-4000-8000-0000000000a1,11100000-0000-4000-8000-0000000000a2,11100000-0000-4000-8000-0000000000af}',
    '{11100000-0000-4000-8000-0000000000a1,11100000-0000-4000-8000-0000000000a2,11100000-0000-4000-8000-0000000000b1}',
    '{11100000-0000-4000-8000-0000000000a1,11100000-0000-4000-8000-0000000000a2,11100000-0000-4000-8000-0000000000a3,11100000-0000-4000-8000-0000000000b1}',
    '{11100000-0000-4000-8000-0000000000a1,11100000-0000-4000-8000-0000000000a2,NULL}',
    '{}', null]
  loop
    st := null;
    begin perform reorder_curriculum_topics('11000000-0000-4000-8000-0000000000a1', txt::uuid[]);
    exception when others then st := sqlstate; end;
    if st is distinct from 'P0002' then raise exception 'FAIL: reorder with % gave %', txt, st; end if;
  end loop;
  if test11.live_order('11000000-0000-4000-8000-0000000000a1') is distinct from 'A3,A1,A2' then
    raise exception 'FAIL: a refused reorder changed the order';
  end if;
  raise notice 'PASS: #11 reorder commits; a list that is not the live topics is refused';
end $$;

-- A genuine duplicate still fails, and only when the constraint is checked.
begin;
update curriculum_topic set order_index = 1 where id = '11100000-0000-4000-8000-0000000000a2';
do $$ begin
  set constraints curriculum_topic_order_uniq immediate;   -- the check COMMIT makes
  raise exception 'FAIL: a duplicate order_index passed the commit-time check';
exception when unique_violation then
  raise notice 'PASS: #11 a genuine duplicate order_index fails at commit';
end $$;
rollback;

-- One UPDATE, and it really does collide while running: with the same
-- constraint made non-deferrable, the same call fails. Rolled back.
reset role;
begin;
create table test11.stmts (op text);
grant insert, select on test11.stmts to authenticated;
create function test11.count_stmt() returns trigger language plpgsql as
  $$ begin insert into test11.stmts values (tg_op); return null; end $$;
create trigger test11_stmt after insert or update or delete on public.curriculum_topic
  for each statement execute function test11.count_stmt();
set local role authenticated;
select reorder_curriculum_topics('11000000-0000-4000-8000-0000000000a1', array[
  '11100000-0000-4000-8000-0000000000a1', '11100000-0000-4000-8000-0000000000a2',
  '11100000-0000-4000-8000-0000000000a3']::uuid[]);
set constraints all immediate;
reset role;
do $$
declare txt text;
begin
  select string_agg(op, ',') into txt from test11.stmts;
  if txt is distinct from 'UPDATE' then raise exception 'FAIL: reorder issued [%], expected one UPDATE', txt; end if;
end $$;
alter table public.curriculum_topic drop constraint curriculum_topic_order_uniq;
alter table public.curriculum_topic add constraint curriculum_topic_order_uniq unique (curriculum_id, order_index);
set local role authenticated;
do $$ begin
  perform reorder_curriculum_topics('11000000-0000-4000-8000-0000000000a1', array[
    '11100000-0000-4000-8000-0000000000a3', '11100000-0000-4000-8000-0000000000a2',
    '11100000-0000-4000-8000-0000000000a1']::uuid[]);
  raise exception 'FAIL: the reorder never collided mid-statement, so the test above proves nothing';
exception when unique_violation then
  raise notice 'PASS: #11 reorder is one UPDATE that collides mid-statement and relies on the deferral';
end $$;
rollback;

-- ---------- duplicate: independent in both directions ----------
set role authenticated;
insert into test11.before
  select 'a', test11.fingerprint('11000000-0000-4000-8000-0000000000a1');
insert into test11.before
  select 'copy_id', duplicate_curriculum('11000000-0000-4000-8000-0000000000a1', ' A copy ')::text;
do $$
declare src uuid := '11000000-0000-4000-8000-0000000000a1'; dup uuid; n int; txt text; c curriculum;
begin
  select v::uuid into dup from test11.before where what = 'copy_id';
  select * into c from curriculum where id = dup;
  if c.name is distinct from 'A copy' or c.description is distinct from 'desc'
     or c.default_session_count is distinct from 4 or c.default_price is distinct from 1200.50
     or c.is_archived is distinct from false or c.tenant_id is distinct from auth.uid() then
    raise exception 'FAIL: the copy is %', c;
  end if;
  select string_agg(concat_ws(':', order_index, title, description, estimated_minutes), ',' order by order_index)
    into txt from curriculum_topic where curriculum_id = dup;
  if txt is distinct from '1:A3:30,2:A1:d1:45,3:A2' then raise exception 'FAIL: copied topics are %', txt; end if;
  select count(*) into n from curriculum_topic a join curriculum_topic b on a.id = b.id
   where a.curriculum_id = src and b.curriculum_id = dup;
  if n <> 0 then raise exception 'FAIL: the copy shares % topic rows', n; end if;
end $$;
-- edit, extend and reorder the copy: the original stays byte-identical
do $$
declare dup uuid; ids uuid[];
begin
  select v::uuid into dup from test11.before where what = 'copy_id';
  select array_agg(id order by order_index desc) into ids from curriculum_topic where curriculum_id = dup;
  perform update_curriculum_topic(ids[1], 'changed', 'changed', 5::smallint);
  perform reorder_curriculum_topics(dup, ids);
  perform add_curriculum_topic(dup, 'extra');
  if test11.live_order(dup) is distinct from 'changed,A1,A3,extra' then
    raise exception 'FAIL: edits to the copy gave %', test11.live_order(dup);
  end if;
  if test11.fingerprint('11000000-0000-4000-8000-0000000000a1') is distinct from
     (select v from test11.before where what = 'a') then
    raise exception 'FAIL: editing the copy changed the original';
  end if;
end $$;
insert into test11.before
  select 'copy', test11.fingerprint(v::uuid) from test11.before where what = 'copy_id';
-- and the reverse: edit, extend, reorder and archive the original
do $$
declare
  src uuid := '11000000-0000-4000-8000-0000000000a1';
  dup uuid; v_new uuid; n int;
begin
  select v::uuid into dup from test11.before where what = 'copy_id';
  v_new := add_curriculum_topic(src, ' A4 ', null, 20::smallint);
  select order_index into n from curriculum_topic where id = v_new and title = 'A4';
  if n is distinct from 5 then   -- after the soft-deleted topic at 4, not onto it
    raise exception 'FAIL: a new topic landed at %, expected 5', n;
  end if;
  perform update_curriculum_topic('11100000-0000-4000-8000-0000000000a1', 'A1 edited', null, null);
  perform reorder_curriculum_topics(src, array[v_new, '11100000-0000-4000-8000-0000000000a1',
    '11100000-0000-4000-8000-0000000000a2', '11100000-0000-4000-8000-0000000000a3']::uuid[]);
  if test11.live_order(src) is distinct from 'A4,A1 edited,A2,A3' then
    raise exception 'FAIL: edits to the original gave %', test11.live_order(src);
  end if;
  if archive_curriculum(src) is distinct from src or archive_curriculum(src) is distinct from src then
    raise exception 'FAIL: archiving is not idempotent';
  end if;
  if test11.fingerprint(dup) is distinct from (select v from test11.before where what = 'copy') then
    raise exception 'FAIL: editing or archiving the original changed the copy';
  end if;
  raise notice 'PASS: #11 a duplicate and its original are independent in both directions';

  -- ---------- archive: hidden from the default list, readable, provenance kept ----------
  if exists (select 1 from list_curricula() l where l.id = src)
     or not exists (select 1 from list_curricula(true) l where l.id = src and l.is_archived and l.topic_count = 4) then
    raise exception 'FAIL: the archived curriculum is listed wrongly';
  end if;
  if get_curriculum(src) ->> 'is_archived' is distinct from 'true'
     or get_curriculum(src) ->> 'default_price' is distinct from '1200.50'
     or get_curriculum(src) #>> '{topics,1,title}' is distinct from 'A1 edited' then
    raise exception 'FAIL: the archived curriculum reads as %', get_curriculum(src);
  end if;
  if (select c::text from course c where id = '11200000-0000-4000-8000-0000000000a1')
     is distinct from (select v from test11.before where what = 'course') then
    raise exception 'FAIL: editing or archiving a curriculum changed a course taught from it';
  end if;
  select count(*) into n from course c join curriculum k on k.id = c.curriculum_id
   where c.id = '11200000-0000-4000-8000-0000000000a1' and k.is_archived;
  if n <> 1 then raise exception 'FAIL: the course lost its curriculum provenance'; end if;
  raise notice 'PASS: #11 archiving keeps the curriculum readable and the course untouched';
end $$;

-- ---------- tenant B's curricula, as tenant A ----------
-- Every refusal is the same one a nonexistent id gets.
do $$
declare q text; target text; st text;
begin
  foreach q in array array[
    $q$select add_curriculum_topic('11000000-0000-4000-8000-0000000000%s', 'x')$q$,
    $q$select update_curriculum_topic('11100000-0000-4000-8000-0000000000%s', 'x', null, null)$q$,
    $q$select reorder_curriculum_topics('11000000-0000-4000-8000-0000000000%s', array['11100000-0000-4000-8000-0000000000b2','11100000-0000-4000-8000-0000000000b1']::uuid[])$q$,
    $q$select duplicate_curriculum('11000000-0000-4000-8000-0000000000%s', 'x')$q$,
    $q$select archive_curriculum('11000000-0000-4000-8000-0000000000%s')$q$]
  loop
    foreach target in array array['b1', 'ff'] loop   -- B's, nobody's
      st := null;
      begin execute format(q, target); exception when others then st := sqlstate; end;
      if st is distinct from 'P0002' then
        raise exception 'FAIL: tenant A, target %: % gave %', target, q, st;
      end if;
    end loop;
  end loop;
  if get_curriculum('11000000-0000-4000-8000-0000000000b1') is not null
     or exists (select 1 from list_curricula(true) l where l.name = 'B template') then
    raise exception 'FAIL: tenant A read tenant B''s curriculum';
  end if;

  -- directly on the table: her own tenant_id, B's curriculum. RLS passes;
  -- the composite key refuses, and says the same for an id nobody has.
  foreach target in array array['b1', 'ff'] loop
    st := null;
    begin
      insert into curriculum_topic (tenant_id, curriculum_id, order_index, title)
        values (auth.uid(), ('11000000-0000-4000-8000-0000000000' || target)::uuid, 3, 'squat');
    exception when others then st := sqlstate; end;
    if st is distinct from '23503' then
      raise exception 'FAIL: a topic under a foreign curriculum (%) gave %', target, st;
    end if;
  end loop;

  -- blank names are refused before anything is written
  foreach q in array array[
    $q$select create_curriculum('  ')$q$,
    $q$select add_curriculum_topic('11000000-0000-4000-8000-0000000000a1', '')$q$,
    $q$select update_curriculum_topic('11100000-0000-4000-8000-0000000000a1', null, null, null)$q$,
    $q$select duplicate_curriculum('11000000-0000-4000-8000-0000000000a1', ' ')$q$]
  loop
    st := null;
    begin execute q; exception when others then st := sqlstate; end;
    if st is distinct from '22023' then raise exception 'FAIL: % gave %', q, st; end if;
  end loop;
end $$;

reset role;
reset request.jwt.claims;
do $$ begin
  if test11.fingerprint('11000000-0000-4000-8000-0000000000b1') is distinct from
     (select v from test11.before where what = 'b') then
    raise exception 'FAIL: tenant A changed tenant B''s curriculum';
  end if;
  raise notice 'PASS: #11 another tenant''s curricula are unreachable and unchanged';
end $$;
drop schema test11 cascade;
-- =============================================================
-- END #11
-- =============================================================

-- =============================================================
-- BEGIN #14 — complete_course / reopen_course; Today without finished courses
-- Requires migration 0009_complete_course.sql.
-- =============================================================
-- Tenants (literal: psql does not interpolate :vars inside DO blocks):
--   J = 14000000-0000-4000-8000-0000000000a0  the caller
--   K = 14000000-0000-4000-8000-0000000000b0  another tenant
-- J1 has two courses; J2 one course with leftover sessions; J3 a draft and a
-- cancelled course. "Today" is 2031-03-10.
reset role;
reset request.jwt.claims;
set timezone = 'UTC';

insert into instructor (id, full_name, phone) values
  ('14000000-0000-4000-8000-0000000000a0', 'Tenant J (#14)', '050-0000141'),
  ('14000000-0000-4000-8000-0000000000b0', 'Tenant K (#14)', '050-0000142');
insert into bride (id, tenant_id, first_name, wedding_date, status) values
  ('14100000-0000-4000-8000-0000000000a1', '14000000-0000-4000-8000-0000000000a0', 'J1', date '2031-04-01', 'active'),
  ('14100000-0000-4000-8000-0000000000a2', '14000000-0000-4000-8000-0000000000a0', 'J2', date '2031-04-01', 'active'),
  ('14100000-0000-4000-8000-0000000000a3', '14000000-0000-4000-8000-0000000000a0', 'J3', date '2031-04-01', 'active'),
  ('14100000-0000-4000-8000-0000000000b1', '14000000-0000-4000-8000-0000000000b0', 'K1', date '2031-04-01', 'active');
insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, status) values
  ('14200000-0000-4000-8000-0000000000a1', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000a1', '{}', date '2031-03-18', 'active'),
  ('14200000-0000-4000-8000-0000000000a9', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000a1', '{}', date '2031-03-18', 'draft'),
  ('14200000-0000-4000-8000-0000000000a2', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000a2', '{}', date '2031-03-18', 'active'),
  ('14200000-0000-4000-8000-0000000000a3', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000a3', '{}', date '2031-03-18', 'draft'),
  ('14200000-0000-4000-8000-0000000000a4', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000a3', '{}', date '2031-03-18', 'cancelled'),
  ('14200000-0000-4000-8000-0000000000b1', '14000000-0000-4000-8000-0000000000b0', '14100000-0000-4000-8000-0000000000b1', '{}', date '2031-03-18', 'active');
insert into session (id, tenant_id, course_id, order_index, scheduled_at, status, deleted_at) values
  ('14300000-0000-4000-8000-0000000000a1', '14000000-0000-4000-8000-0000000000a0', '14200000-0000-4000-8000-0000000000a1', 1, '2031-03-03 15:00+00', 'done',      null),
  -- J2: one done today, one planned today, one planned later, one unscheduled;
  -- plus a cancelled and a soft-deleted planned one, neither outstanding
  ('14300000-0000-4000-8000-0000000000b1', '14000000-0000-4000-8000-0000000000a0', '14200000-0000-4000-8000-0000000000a2', 1, '2031-03-10 09:00+00', 'done',      null),
  ('14300000-0000-4000-8000-0000000000b2', '14000000-0000-4000-8000-0000000000a0', '14200000-0000-4000-8000-0000000000a2', 2, '2031-03-10 15:00+00', 'planned',   null),
  ('14300000-0000-4000-8000-0000000000b3', '14000000-0000-4000-8000-0000000000a0', '14200000-0000-4000-8000-0000000000a2', 3, '2031-03-17 15:00+00', 'planned',   null),
  ('14300000-0000-4000-8000-0000000000b4', '14000000-0000-4000-8000-0000000000a0', '14200000-0000-4000-8000-0000000000a2', 4, null,                  'planned',   null),
  ('14300000-0000-4000-8000-0000000000b5', '14000000-0000-4000-8000-0000000000a0', '14200000-0000-4000-8000-0000000000a2', 5, '2031-03-09 15:00+00', 'cancelled', null),
  ('14300000-0000-4000-8000-0000000000b6', '14000000-0000-4000-8000-0000000000a0', '14200000-0000-4000-8000-0000000000a2', 6, '2031-03-20 15:00+00', 'planned',   now());

-- ---------- shape and grants ----------
do $$
declare
  sig text;
  f   pg_proc%rowtype;
begin
  foreach sig in array array['public.complete_course(uuid,integer)', 'public.reopen_course(uuid)'] loop
    select * into f from pg_proc where oid = to_regprocedure(sig);
    if f.oid is null then raise exception 'FAIL: % is missing', sig; end if;
    if f.prosecdef then raise exception 'FAIL: % is SECURITY DEFINER (invariant 1)', sig; end if;
    if f.prokind <> 'f' then raise exception 'FAIL: % is not a function; a procedure can COMMIT midway', sig; end if;
    if f.proconfig is distinct from array['search_path=pg_catalog, pg_temp'] then
      raise exception 'FAIL: % search_path is %', sig, f.proconfig;
    end if;
    if not has_function_privilege('authenticated', f.oid, 'execute') then
      raise exception 'FAIL: authenticated cannot execute %', sig;
    end if;
    if has_function_privilege('anon', f.oid, 'execute')
       or has_function_privilege('service_role', f.oid, 'execute')
       or exists (select 1 from aclexplode(f.proacl) a where a.grantee = 0) then
      raise exception 'FAIL: % is executable beyond authenticated', sig;
    end if;
  end loop;
  raise notice 'PASS: complete_course/reopen_course are invoker-rights, pinned, granted only to authenticated';
end $$;

-- ---------- refusals: other tenant, wrong state, no caller ----------
set role authenticated;
set request.jwt.claims = '{"sub":"14000000-0000-4000-8000-0000000000b0"}';
do $$
declare c uuid;
begin
  -- K addresses J's courses by primary key, acknowledging everything
  foreach c in array array['14200000-0000-4000-8000-0000000000a1', '14200000-0000-4000-8000-0000000000a2']::uuid[] loop
    begin
      perform complete_course(c, 1000);
      raise exception 'FAIL: tenant K completed tenant J''s course';
    exception when no_data_found then null;
    end;
    begin
      perform reopen_course(c);
      raise exception 'FAIL: tenant K reopened tenant J''s course';
    exception when no_data_found then null;
    end;
  end loop;
end $$;

set request.jwt.claims = '{"sub":"14000000-0000-4000-8000-0000000000a0"}';
do $$
declare c uuid;
begin
  -- draft, cancelled, nonexistent: indistinguishable from "not yours"
  foreach c in array array['14200000-0000-4000-8000-0000000000a3', '14200000-0000-4000-8000-0000000000a4',
                           '14200000-0000-4000-8000-0000000000ff', null]::uuid[] loop
    begin
      perform complete_course(c, 1000);
      raise exception 'FAIL: completed course % from a state that does not allow it', c;
    exception when no_data_found then null;
    end;
    begin
      perform reopen_course(c);
      raise exception 'FAIL: reopened course % from a state that does not allow it', c;
    exception when no_data_found then null;
    end;
  end loop;
end $$;

set request.jwt.claims = '{}';
do $$
begin
  begin
    perform complete_course('14200000-0000-4000-8000-0000000000a1');
    raise exception 'FAIL: complete_course ran without a caller';
  exception when invalid_authorization_specification then null;
  end;
  begin
    perform reopen_course('14200000-0000-4000-8000-0000000000a1');
    raise exception 'FAIL: reopen_course ran without a caller';
  exception when invalid_authorization_specification then null;
  end;
end $$;

reset role;
do $$
begin
  if exists (select 1 from course where tenant_id in ('14000000-0000-4000-8000-0000000000a0', '14000000-0000-4000-8000-0000000000b0')
             and (status = 'completed' or completed_at is not null))
     or exists (select 1 from bride where tenant_id in ('14000000-0000-4000-8000-0000000000a0', '14000000-0000-4000-8000-0000000000b0')
                and status <> 'active') then
    raise exception 'FAIL: a refused call changed a row';
  end if;
  raise notice 'PASS: other tenant, wrong state and no caller are all refused, changing nothing';
end $$;

-- ---------- outstanding sessions, Today, the metric, and back again ----------
set role authenticated;
set request.jwt.claims = '{"sub":"14000000-0000-4000-8000-0000000000a0"}';
do $$
declare
  r        record;
  before_s text;
  doc      jsonb;
  n        int;
  J2 constant uuid := '14200000-0000-4000-8000-0000000000a2';
begin
  select string_agg(s::text, '|' order by s.id) into before_s from session s where s.course_id = J2;

  -- Baseline: J2 ranks critical and both of her sessions are on today's list.
  select risk_level::text as lvl into r from course_risk(date '2031-03-10') where course_id = J2;
  if r.lvl is distinct from 'critical' then raise exception 'FAIL: fixture J2 ranks %, expected critical', r.lvl; end if;
  if not exists (select 1 from v_course_risk where course_id = J2) then
    raise exception 'FAIL: fixture J2 is not in v_course_risk before completion';
  end if;
  doc := today_screen(date '2031-03-10', '14500000-0000-4000-8000-000000000001');
  if jsonb_array_length(doc -> 'sessions_today') <> 2 then
    raise exception 'FAIL: fixture: % sessions today, expected 2', jsonb_array_length(doc -> 'sessions_today');
  end if;

  -- Unacknowledged, null, and one fewer than there are: refused, with the count.
  for n in select * from unnest(array[0, null, 2]) loop
    select * into r from complete_course(J2, n);
    if r.outcome is distinct from 'outstanding' or r.outstanding_sessions <> 3 then
      raise exception 'FAIL: acknowledging % of 3 gave %', n, r;
    end if;
  end loop;
  if exists (select 1 from course where id = J2 and (status <> 'active' or completed_at is not null))
     or (select status from bride where id = '14100000-0000-4000-8000-0000000000a2') <> 'active' then
    raise exception 'FAIL: an outstanding refusal changed the course or the bride';
  end if;

  -- Acknowledged: both statuses, sessions untouched.
  select * into r from complete_course(J2, 3);
  if r.outcome <> 'completed' or r.outstanding_sessions <> 3 or r.bride_status <> 'completed' then
    raise exception 'FAIL: acknowledged completion returned %', r;
  end if;
  if not exists (select 1 from course c join bride b on b.id = c.bride_id
                 where c.id = J2 and c.status = 'completed' and c.completed_at is not null and b.status = 'completed') then
    raise exception 'FAIL: completion did not set both statuses';
  end if;
  if (select string_agg(s::text, '|' order by s.id) from session s where s.course_id = J2) is distinct from before_s then
    raise exception 'FAIL: completion altered a session';
  end if;

  -- Gone from the risk list, on the live view and at any date; still a done
  -- session today, no longer a planned one.
  if exists (select 1 from v_course_risk where course_id = J2)
     or exists (select 1 from course_risk(date '2031-03-10') where course_id = J2)
     or exists (select 1 from course_risk(date '2035-01-01') where course_id = J2) then
    raise exception 'FAIL: a completed course still ranks';
  end if;
  doc := today_screen(date '2031-03-10', '14500000-0000-4000-8000-000000000002');
  if jsonb_path_exists(doc, '$.courses[*] ? (@.course_id == "14200000-0000-4000-8000-0000000000a2")') then
    raise exception 'FAIL: a completed course is in today_screen.courses';
  end if;
  if (select jsonb_agg(t ->> 'session_id') from jsonb_array_elements(doc -> 'sessions_today') t)
     is distinct from '["14300000-0000-4000-8000-0000000000b1"]'::jsonb then
    raise exception 'FAIL: today''s sessions after completion: %', doc -> 'sessions_today';
  end if;

  -- The metric: this course did not hold every session, and that is countable.
  if not exists (select 1 from course c where c.id = J2 and c.status = 'completed'
                 and exists (select 1 from session s where s.course_id = c.id and s.status = 'planned' and s.deleted_at is null)) then
    raise exception 'FAIL: "completed with sessions never held" is not computable';
  end if;

  raise notice 'PASS: outstanding sessions are refused with their count, acknowledged explicitly, never altered; Today is clear';
end $$;

-- A retry, in a later transaction, must not move completed_at.
do $$
declare
  r      record;
  before timestamptz := (select completed_at from course where id = '14200000-0000-4000-8000-0000000000a2');
begin
  select * into r from complete_course('14200000-0000-4000-8000-0000000000a2');
  if r.outcome <> 'completed' or r.bride_status <> 'completed' then raise exception 'FAIL: retry returned %', r; end if;
  if (select completed_at from course where id = '14200000-0000-4000-8000-0000000000a2') is distinct from before then
    raise exception 'FAIL: a retry moved completed_at';
  end if;

  select * into r from reopen_course('14200000-0000-4000-8000-0000000000a2');
  if r.bride_status <> 'active' or not exists (
       select 1 from course where id = '14200000-0000-4000-8000-0000000000a2' and status = 'active' and completed_at is null) then
    raise exception 'FAIL: reopen did not restore the course and bride (%)', r;
  end if;
  if not exists (select 1 from course_risk(date '2031-03-10')
                 where course_id = '14200000-0000-4000-8000-0000000000a2' and risk_level = 'critical') then
    raise exception 'FAIL: a reopened course does not rank as it did';
  end if;
  raise notice 'PASS: a retry changes nothing; reopen restores the course, the bride and the risk';
end $$;

-- ---------- a bride with two courses ----------
do $$
declare r record;
begin
  -- J1's other course is a draft: she is still being taught
  select * into r from complete_course('14200000-0000-4000-8000-0000000000a1');
  if r.outcome <> 'completed' or r.bride_status <> 'active' then
    raise exception 'FAIL: bride with another open course: %', r;
  end if;
  update course set status = 'active' where id = '14200000-0000-4000-8000-0000000000a9';
  select * into r from complete_course('14200000-0000-4000-8000-0000000000a9');
  if r.bride_status <> 'completed' then
    raise exception 'FAIL: completing her last open course did not archive her: %', r;
  end if;
  -- a status she set after archiving is not overwritten by reopening
  update bride set status = 'paused' where id = '14100000-0000-4000-8000-0000000000a1';
  select * into r from reopen_course('14200000-0000-4000-8000-0000000000a9');
  if r.bride_status <> 'paused' then raise exception 'FAIL: reopen overwrote a later bride status: %', r; end if;
  raise notice 'PASS: a bride is archived only with her last open course';
end $$;

-- ---------- a stray draft, a cancelled bride, soft-deleted rows ----------
reset role;
insert into bride (id, tenant_id, first_name, status, deleted_at) values
  ('14100000-0000-4000-8000-0000000000c1', '14000000-0000-4000-8000-0000000000a0', 'stray draft',     'active',    null),
  ('14100000-0000-4000-8000-0000000000c2', '14000000-0000-4000-8000-0000000000a0', 'cancelled',       'cancelled', null),
  ('14100000-0000-4000-8000-0000000000c3', '14000000-0000-4000-8000-0000000000a0', 'lead',            'lead',      null),
  ('14100000-0000-4000-8000-0000000000c4', '14000000-0000-4000-8000-0000000000a0', 'paused',          'paused',    null),
  ('14100000-0000-4000-8000-0000000000c5', '14000000-0000-4000-8000-0000000000a0', 'deleted course',  'active',    null),
  ('14100000-0000-4000-8000-0000000000c6', '14000000-0000-4000-8000-0000000000a0', 'deleted bride',   'active',    now()),
  ('14100000-0000-4000-8000-0000000000c7', '14000000-0000-4000-8000-0000000000a0', 'deleted sibling', 'active',    null);
insert into course (id, tenant_id, bride_id, curriculum_snapshot, status, deleted_at) values
  ('14200000-0000-4000-8000-0000000000c1', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c1', '{}', 'active', null),
  ('14200000-0000-4000-8000-0000000000d1', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c1', '{}', 'draft',  null),
  ('14200000-0000-4000-8000-0000000000c2', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c2', '{}', 'active', null),
  ('14200000-0000-4000-8000-0000000000c3', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c3', '{}', 'active', null),
  ('14200000-0000-4000-8000-0000000000c4', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c4', '{}', 'active', null),
  ('14200000-0000-4000-8000-0000000000c5', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c5', '{}', 'active', now()),
  ('14200000-0000-4000-8000-0000000000c6', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c6', '{}', 'active', null),
  ('14200000-0000-4000-8000-0000000000c7', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c7', '{}', 'active', null),
  ('14200000-0000-4000-8000-0000000000d7', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000c7', '{}', 'active', now());
set role authenticated;

do $$
declare r record;
begin
  select * into r from complete_course('14200000-0000-4000-8000-0000000000c1');
  if r.outcome <> 'completed' or r.bride_status <> 'active' then
    raise exception 'FAIL: fixture: a draft should hold the bride out of the archive: %', r;
  end if;
end $$;
-- a separate transaction, so that a moved completed_at would show
do $$
declare
  r      record;
  before timestamptz := (select completed_at from course where id = '14200000-0000-4000-8000-0000000000c1');
begin
  update course set deleted_at = now() where id = '14200000-0000-4000-8000-0000000000d1';
  select * into r from complete_course('14200000-0000-4000-8000-0000000000c1');
  if r.bride_status is distinct from 'completed'
     or (select status from bride where id = '14100000-0000-4000-8000-0000000000c1') <> 'completed' then
    raise exception 'FAIL: with the stray draft gone, a repeated completion did not archive her: %', r;
  end if;
  if before is null
     or (select completed_at from course where id = '14200000-0000-4000-8000-0000000000c1') is distinct from before then
    raise exception 'FAIL: archiving on a repeated call moved completed_at';
  end if;
  raise notice 'PASS: a stray draft does not leave the bride unarchivable';
end $$;

do $$
declare
  r record;
  c uuid;
begin
  -- cancelled: her course completes and reopens; she stays cancelled throughout,
  -- including on a repeated completion
  for i in 1..2 loop
    select * into r from complete_course('14200000-0000-4000-8000-0000000000c2');
    if r.outcome <> 'completed' or r.bride_status is distinct from 'cancelled' then
      raise exception 'FAIL: completing a cancelled bride''s course: %', r;
    end if;
  end loop;
  select * into r from reopen_course('14200000-0000-4000-8000-0000000000c2');
  if r.bride_status is distinct from 'cancelled'
     or (select status from bride where id = '14100000-0000-4000-8000-0000000000c2') <> 'cancelled' then
    raise exception 'FAIL: reopening changed a cancelled bride: %', r;
  end if;

  -- lead and paused are archived; both come back as active, by decision
  foreach c in array array['14200000-0000-4000-8000-0000000000c3', '14200000-0000-4000-8000-0000000000c4']::uuid[] loop
    select * into r from complete_course(c);
    if r.bride_status is distinct from 'completed' then raise exception 'FAIL: not archived from lead/paused: %', r; end if;
    select * into r from reopen_course(c);
    if r.bride_status is distinct from 'active' then raise exception 'FAIL: reopen from lead/paused: %', r; end if;
  end loop;
  raise notice 'PASS: archived from lead, active or paused; a cancelled bride stays cancelled';
end $$;

do $$
declare
  r record;
  c uuid;
begin
  -- a soft-deleted course, and a live course of a soft-deleted bride
  foreach c in array array['14200000-0000-4000-8000-0000000000c5', '14200000-0000-4000-8000-0000000000c6']::uuid[] loop
    begin
      perform complete_course(c);
      raise exception 'FAIL: completed %, whose course or bride is soft-deleted', c;
    exception when no_data_found then null;
    end;
    begin
      perform reopen_course(c);
      raise exception 'FAIL: reopened %, whose course or bride is soft-deleted', c;
    exception when no_data_found then null;
    end;
  end loop;

  -- a soft-deleted sibling course is not an open one
  select * into r from complete_course('14200000-0000-4000-8000-0000000000c7');
  if r.bride_status is distinct from 'completed' then
    raise exception 'FAIL: a soft-deleted course kept its bride out of the archive: %', r;
  end if;
  raise notice 'PASS: soft-deleted courses and brides are refused, and do not count as open';
end $$;

-- ---------- concurrency: the row locks ----------
-- Two real backends, as in #37. In each case connection 1 holds an uncommitted
-- change, connection 2 must WAIT for it, and must then act on what it
-- committed. pg_blocking_pids() says whether it waited, so nothing here depends
-- on timing. Each case needs a distinct lock:
--   1. complete / complete        : the bride lock in complete_course
--   2. reopen / complete          : the bride lock in reopen_course
--   3. session insert / complete  : the course lock in complete_course
reset role;
insert into bride (id, tenant_id, first_name, status)
select ('14100000-0000-4000-8000-0000000000e' || g)::uuid, '14000000-0000-4000-8000-0000000000a0', 'concurrent', 'active'
from generate_series(1, 3) g;
insert into course (id, tenant_id, bride_id, curriculum_snapshot, status, completed_at) values
  ('14200000-0000-4000-8000-0000000000e1', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000e1', '{}', 'active',    null),
  ('14200000-0000-4000-8000-0000000000f1', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000e1', '{}', 'active',    null),
  ('14200000-0000-4000-8000-0000000000e2', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000e2', '{}', 'completed', now()),
  ('14200000-0000-4000-8000-0000000000f2', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000e2', '{}', 'active',    null),
  ('14200000-0000-4000-8000-0000000000f3', '14000000-0000-4000-8000-0000000000a0', '14100000-0000-4000-8000-0000000000e3', '{}', 'active',    null);

create schema test14;
create extension dblink schema test14;
do $$
declare
  conninfo text := format('dbname=%s user=%s port=%s host=%s',
                          current_database(), current_user, current_setting('port'),
                          split_part(current_setting('unix_socket_directories'), ',', 1));
  first_sql text[] := array[
    'select 1 from public.complete_course(''14200000-0000-4000-8000-0000000000e1'')',
    'select 1 from public.reopen_course(''14200000-0000-4000-8000-0000000000e2'')',
    'insert into public.session (tenant_id, course_id, order_index) values '
      || '(''14000000-0000-4000-8000-0000000000a0'', ''14200000-0000-4000-8000-0000000000f3'', 1) returning 1'];
  expected text[] := array['completed/completed', 'completed/active', 'outstanding/active'];
  c text; pid2 int; got text; waited boolean;
begin
  foreach c in array array['c14_1', 'c14_2'] loop
    perform test14.dblink_connect(c, conninfo);
    perform test14.dblink_exec(c, 'set role authenticated');
    perform test14.dblink_exec(c, 'set request.jwt.claims = ''{"sub":"14000000-0000-4000-8000-0000000000a0"}''');
  end loop;
  select p into pid2 from test14.dblink('c14_2', 'select pg_backend_pid()') as t(p int);

  for i in 1..3 loop
    perform test14.dblink_exec('c14_1', 'begin');
    perform * from test14.dblink('c14_1', first_sql[i]) as t(x int);
    perform test14.dblink_send_query('c14_2', format(
      'select outcome || ''/'' || bride_status from public.complete_course(''14200000-0000-4000-8000-0000000000f%s'')', i));
    loop
      waited := cardinality(pg_blocking_pids(pid2)) > 0;
      exit when waited or test14.dblink_is_busy('c14_2') = 0;
      perform pg_sleep(0.01);
    end loop;
    perform test14.dblink_exec('c14_1', 'commit');
    select r into got from test14.dblink_get_result('c14_2') as t(r text);
    perform * from test14.dblink_get_result('c14_2') as t(r text);  -- terminating empty set
    if got is distinct from expected[i] or not waited then
      raise exception 'FAIL: concurrency case %: got % (waited: %), expected % after waiting', i, got, waited, expected[i];
    end if;
  end loop;

  perform test14.dblink_disconnect('c14_1');
  perform test14.dblink_disconnect('c14_2');
  raise notice 'PASS: complete_course waits for a concurrent complete, reopen or session insert, and sees its result';
end $$;
drop schema test14 cascade;

-- ---------- atomicity: if the bride update fails, the course is not completed ----------
reset role;
create function pg_temp.reject_archive() returns trigger language plpgsql as
  $t$ begin raise exception 'forced failure (#14)' using errcode = 'P0014'; end $t$;
create trigger reject_archive before update on bride
  for each row when (new.status = 'completed') execute function pg_temp.reject_archive();
set role authenticated;
do $$
begin
  begin
    perform complete_course('14200000-0000-4000-8000-0000000000a2', 3);
    raise exception 'FAIL: the forced bride failure did not reach the caller';
  exception when sqlstate 'P0014' then null;
  end;
  if (select status from course where id = '14200000-0000-4000-8000-0000000000a2') <> 'active' then
    raise exception 'FAIL: the course was completed without its bride';
  end if;
  raise notice 'PASS: course and bride complete together or not at all';
end $$;
reset role;
drop trigger reject_archive on bride;

-- ---------- grants, behaviourally ----------
do $$
declare rl text;
begin
  foreach rl in array array['anon', 'service_role'] loop
    execute format('set local role %I', rl);
    begin
      perform public.complete_course('14200000-0000-4000-8000-0000000000a2', 3);
      raise exception 'FAIL: % executed complete_course', rl;
    exception when insufficient_privilege then null;
    end;
    begin
      perform public.reopen_course('14200000-0000-4000-8000-0000000000a2');
      raise exception 'FAIL: % executed reopen_course', rl;
    exception when insufficient_privilege then null;
    end;
    reset role;
  end loop;
  raise notice 'PASS: anon and service_role are refused both functions';
end $$;
reset request.jwt.claims;
-- =============================================================
-- END #14
-- =============================================================

-- =============================================================
-- BEGIN #55 — tenant-scoped foreign keys: no attaching rows to another
-- tenant's bride, course or session
-- Requires migration 0010_tenant_scoped_fks.sql.
-- =============================================================
-- Seeded as superuser. Own ids (…55x), so the section does not depend on
-- what earlier sections left behind.
reset role;
insert into bride (id, tenant_id, first_name, wedding_date, status) values
  ('a1000000-0000-4000-8000-000000000551', 'a0000000-0000-4000-8000-000000000001', 'FkA', current_date + 90, 'active'),
  ('b1000000-0000-4000-8000-000000000551', 'b0000000-0000-4000-8000-000000000002', 'FkB', current_date + 90, 'active');
insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, status) values
  ('a2000000-0000-4000-8000-000000000551', 'a0000000-0000-4000-8000-000000000001',
   'a1000000-0000-4000-8000-000000000551', '{}', current_date + 76, 'active'),
  ('b2000000-0000-4000-8000-000000000551', 'b0000000-0000-4000-8000-000000000002',
   'b1000000-0000-4000-8000-000000000551', '{}', current_date + 76, 'active');
insert into session (id, tenant_id, course_id, order_index, scheduled_at, status) values
  ('a3000000-0000-4000-8000-000000000551', 'a0000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-000000000551', 1, now() + interval '5 days', 'planned'),
  ('b3000000-0000-4000-8000-000000000551', 'b0000000-0000-4000-8000-000000000002',
   'b2000000-0000-4000-8000-000000000551', 1, now() + interval '5 days', 'planned');
insert into payment (id, tenant_id, course_id, amount, method, paid_at) values
  ('a5000000-0000-4000-8000-000000000550', 'a0000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-000000000551', 100, 'cash', current_date);

-- ---------- catalog: four composite FKs, validated, actions preserved, no leftovers ----------
do $$
declare r record; n int;
begin
  for r in
    select * from (values
      ('course',  'course_bride_tenant_fk',             'bride',   'bride_id,tenant_id',                    'c', null::text),
      ('session', 'session_course_tenant_fk',           'course',  'course_id,tenant_id',                   'c', null),
      ('payment', 'payment_course_tenant_fk',           'course',  'course_id,tenant_id',                   'c', null),
      ('session', 'session_rescheduled_from_tenant_fk', 'session', 'rescheduled_from_session_id,tenant_id', 'n', 'rescheduled_from_session_id')
    ) v(child, conname, parent, cols, deltype, setcols)
  loop
    select count(*) into n
      from pg_constraint k
     where k.conrelid = ('public.' || r.child)::regclass
       and k.conname = r.conname
       and k.contype = 'f'
       and k.convalidated
       and k.confrelid = ('public.' || r.parent)::regclass
       and k.confdeltype = r.deltype::"char"
       and (select string_agg(a.attname, ',' order by u.ord)
              from unnest(k.conkey) with ordinality u(attnum, ord)
              join pg_attribute a on a.attrelid = k.conrelid and a.attnum = u.attnum) = r.cols
       and (select string_agg(a.attname, ',' order by u.ord)
              from unnest(k.confkey) with ordinality u(attnum, ord)
              join pg_attribute a on a.attrelid = k.confrelid and a.attnum = u.attnum) = 'id,tenant_id'
       and (select string_agg(a.attname, ',')
              from unnest(k.confdelsetcols) u(attnum)
              join pg_attribute a on a.attrelid = k.conrelid and a.attnum = u.attnum)
           is not distinct from r.setcols;
    if n <> 1 then
      raise exception 'FAIL: %.% is not a validated (%) -> %(id,tenant_id) FK with on-delete % (set cols %)',
        r.child, r.conname, r.cols, r.parent, r.deltype, r.setcols;
    end if;

    -- exactly one FK from child to parent over the child column: a leftover
    -- single-column FK would make PostgREST embedding ambiguous (PGRST201)
    select count(*) into n
      from pg_constraint k
     where k.conrelid = ('public.' || r.child)::regclass
       and k.contype = 'f'
       and k.confrelid = ('public.' || r.parent)::regclass
       and (select attname from pg_attribute
             where attrelid = k.conrelid and attnum = k.conkey[1]) = split_part(r.cols, ',', 1);
    if n <> 1 then
      raise exception 'FAIL: % FKs from %.% to %, expected exactly 1',
        n, r.child, split_part(r.cols, ',', 1), r.parent;
    end if;
  end loop;
  raise notice 'PASS: #55 four tenant-scoped FKs present, validated, actions preserved, no single-column leftovers';
end $$;

-- =============================================================
-- As tenant A: every attach to a tenant-B object is a foreign_key_violation
-- (RLS WITH CHECK is satisfied — tenant_id is A's own — so what rejects
-- the row is the composite key, not the policy)
-- =============================================================
set role authenticated;
set request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';

do $$
declare st_real text; st_fake text;
begin
  -- course.bride_id -> B's bride
  begin
    insert into course (tenant_id, bride_id, curriculum_snapshot)
      values (auth.uid(), 'b1000000-0000-4000-8000-000000000551', '{}');
    raise exception 'FAIL: tenant A created a course on tenant B''s bride';
  exception when foreign_key_violation then null;
  end;

  -- session.course_id -> B's course
  begin
    insert into session (tenant_id, course_id, order_index)
      values (auth.uid(), 'b2000000-0000-4000-8000-000000000551', 9);
    raise exception 'FAIL: tenant A created a session on tenant B''s course';
  exception when foreign_key_violation then null;
  end;

  -- payment.course_id -> B's course
  begin
    insert into payment (tenant_id, course_id, amount, method, paid_at)
      values (auth.uid(), 'b2000000-0000-4000-8000-000000000551', 100, 'cash', current_date);
    raise exception 'FAIL: tenant A recorded a payment against tenant B''s course';
  exception when foreign_key_violation then null;
  end;

  -- session.rescheduled_from_session_id -> B's session
  begin
    insert into session (tenant_id, course_id, order_index, rescheduled_from_session_id)
      values (auth.uid(), 'a2000000-0000-4000-8000-000000000551', 9,
              'b3000000-0000-4000-8000-000000000551');
    raise exception 'FAIL: tenant A rescheduled from tenant B''s session';
  exception when foreign_key_violation then null;
  end;

  -- the same holds on UPDATE of an existing own row
  begin
    update course set bride_id = 'b1000000-0000-4000-8000-000000000551'
     where id = 'a2000000-0000-4000-8000-000000000551';
    raise exception 'FAIL: tenant A re-pointed her course at tenant B''s bride';
  exception when foreign_key_violation then null;
  end;
  begin
    update session set rescheduled_from_session_id = 'b3000000-0000-4000-8000-000000000551'
     where id = 'a3000000-0000-4000-8000-000000000551';
    raise exception 'FAIL: tenant A re-pointed her session at tenant B''s session';
  exception when foreign_key_violation then null;
  end;
  begin
    update session set course_id = 'b2000000-0000-4000-8000-000000000551'
     where id = 'a3000000-0000-4000-8000-000000000551';
    raise exception 'FAIL: tenant A moved her session onto tenant B''s course';
  exception when foreign_key_violation then null;
  end;
  begin
    update payment set course_id = 'b2000000-0000-4000-8000-000000000551'
     where id = 'a5000000-0000-4000-8000-000000000550';
    raise exception 'FAIL: tenant A moved her payment onto tenant B''s course';
  exception when foreign_key_violation then null;
  end;

  -- the existence oracle is closed FOR THE FK PATH: B's real id and an id
  -- that exists nowhere fail identically. A primary-key collision (23505 on
  -- an insert that reuses a known id) still confirms the id exists; that is
  -- a rule for lib/data/, not for this constraint.
  begin
    insert into payment (tenant_id, course_id, amount, method, paid_at)
      values (auth.uid(), 'b2000000-0000-4000-8000-000000000551', 1, 'cash', current_date);
  exception when others then st_real := sqlstate;
  end;
  begin
    insert into payment (tenant_id, course_id, amount, method, paid_at)
      values (auth.uid(), 'f2000000-0000-4000-8000-0000000005ff', 1, 'cash', current_date);
  exception when others then st_fake := sqlstate;
  end;
  if st_real is distinct from '23503' or st_fake is distinct from '23503' then
    raise exception 'FAIL: B''s course id (%) and a nonexistent id (%) are distinguishable', st_real, st_fake;
  end if;

  raise notice 'PASS: #55 cross-tenant attach rejected on all four FKs (insert and update), no FK-path existence oracle';
end $$;

-- ---------- same-tenant behaviour unchanged ----------
do $$
declare n int;
begin
  insert into course (id, tenant_id, bride_id, curriculum_snapshot)
    values ('a2000000-0000-4000-8000-000000000552', auth.uid(),
            'a1000000-0000-4000-8000-000000000551', '{}');
  insert into session (id, tenant_id, course_id, order_index, status)
    values ('a3000000-0000-4000-8000-000000000552', auth.uid(),
            'a2000000-0000-4000-8000-000000000551', 2, 'planned');
  insert into session (id, tenant_id, course_id, order_index, rescheduled_from_session_id)
    values ('a3000000-0000-4000-8000-000000000553', auth.uid(),
            'a2000000-0000-4000-8000-000000000551', 3, 'a3000000-0000-4000-8000-000000000552');
  insert into session (id, tenant_id, course_id, order_index)
    values ('a3000000-0000-4000-8000-000000000554', auth.uid(),
            'a2000000-0000-4000-8000-000000000552', 1);
  insert into payment (id, tenant_id, course_id, amount, method, paid_at)
    values ('a5000000-0000-4000-8000-000000000551', auth.uid(),
            'a2000000-0000-4000-8000-000000000551', 250, 'bit', current_date);
  update session set location = 'Same tenant'
   where id = 'a3000000-0000-4000-8000-000000000553';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'FAIL: same-tenant session update affected % rows', n; end if;
  raise notice 'PASS: #55 same-tenant inserts and updates on all four FKs succeed';
end $$;

-- ---------- a parent cannot change tenant under its children (as superuser) ----------
-- No policy lets an instructor rewrite tenant_id, but a superuser / service
-- role can; the composite keys (ON UPDATE NO ACTION) must still refuse to
-- move a parent into another tenant while children point at it.
reset role;
do $$
declare con text;
begin
  -- bride with courses -> course_bride_tenant_fk
  con := null;
  begin
    update bride set tenant_id = 'b0000000-0000-4000-8000-000000000002'
     where id = 'a1000000-0000-4000-8000-000000000551';
  exception when foreign_key_violation then
    get stacked diagnostics con = constraint_name;
  end;
  if con is distinct from 'course_bride_tenant_fk' then
    raise exception 'FAIL: moving a bride with courses to tenant B was not stopped by course_bride_tenant_fk (got %)', con;
  end if;

  -- course with sessions -> session_course_tenant_fk. bride_id moves with it
  -- to B's bride, so the course's own key is satisfied and only the
  -- children can object (course 552 has a session and no payment).
  con := null;
  begin
    update course set tenant_id = 'b0000000-0000-4000-8000-000000000002',
                      bride_id  = 'b1000000-0000-4000-8000-000000000551'
     where id = 'a2000000-0000-4000-8000-000000000552';
  exception when foreign_key_violation then
    get stacked diagnostics con = constraint_name;
  end;
  if con is distinct from 'session_course_tenant_fk' then
    raise exception 'FAIL: moving a course with sessions to tenant B was not stopped by session_course_tenant_fk (got %)', con;
  end if;

  raise notice 'PASS: #55 a bride or course cannot change tenant under its children';
end $$;

-- ---------- referential actions, exercised (hard deletes, as superuser) ----------
do $$
declare n int; t uuid; p uuid;
begin
  -- SET NULL (rescheduled_from_session_id) nulls the pointer, keeps tenant_id
  delete from session where id = 'a3000000-0000-4000-8000-000000000552';
  select tenant_id, rescheduled_from_session_id into t, p
    from session where id = 'a3000000-0000-4000-8000-000000000553';
  if not found then raise exception 'FAIL: deleting the original session deleted the rescheduled one'; end if;
  if p is not null then raise exception 'FAIL: rescheduled_from_session_id not nulled (%)', p; end if;
  if t is distinct from 'a0000000-0000-4000-8000-000000000001' then
    raise exception 'FAIL: SET NULL touched session.tenant_id (%)', t;
  end if;

  -- CASCADE: bride -> course -> session, payment
  delete from bride where id = 'a1000000-0000-4000-8000-000000000551';
  select count(*) into n from course
   where id in ('a2000000-0000-4000-8000-000000000551', 'a2000000-0000-4000-8000-000000000552');
  if n <> 0 then raise exception 'FAIL: % courses survived their bride''s deletion', n; end if;
  select count(*) into n from session where course_id = 'a2000000-0000-4000-8000-000000000551';
  if n <> 0 then raise exception 'FAIL: % sessions survived their course''s deletion', n; end if;
  select count(*) into n from payment where course_id = 'a2000000-0000-4000-8000-000000000551';
  if n <> 0 then raise exception 'FAIL: % payments survived their course''s deletion', n; end if;

  -- and tenant B's objects were never touched
  select count(*) into n from session where id = 'b3000000-0000-4000-8000-000000000551';
  if n <> 1 then raise exception 'FAIL: tenant B''s session disappeared'; end if;

  raise notice 'PASS: #55 cascade and set-null (column list) semantics preserved';
end $$;

delete from bride where id = 'b1000000-0000-4000-8000-000000000551';
-- =============================================================
-- END #55
-- =============================================================

-- =============================================================
-- BEGIN #53 — containment: portal_reader / portal_owner; service_role holds
--             nothing in `public`
-- Requires migration 0011_portal_database_login.sql. Decision: ADR-0010.
-- Uses the #37 fixtures (tokens tok-37-*). Literal ids:
--   bride A live   a1000000-0000-4000-8000-000000000371  (tenant A)
--   bride B live   b1000000-0000-4000-8000-000000000371  (tenant B, no course)
--   course         a2000000-0000-4000-8000-000000000531
--   request ids    53000000-0000-4000-8000-00000000000N
-- =============================================================
insert into course (id, tenant_id, bride_id, curriculum_snapshot, target_end_date, status) values
  ('a2000000-0000-4000-8000-000000000531', 'a0000000-0000-4000-8000-000000000001',
   'a1000000-0000-4000-8000-000000000371', '{}', current_date + 30, 'active');
insert into session (id, tenant_id, course_id, order_index, scheduled_at, location, status, deleted_at) values
  ('a3000000-0000-4000-8000-000000000531', 'a0000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-000000000531', 1, now() + interval '3 days', 'Herzl 14', 'planned', null),
  ('a3000000-0000-4000-8000-000000000532', 'a0000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-000000000531', 2, now() + interval '10 days', null, 'planned', null),
  ('a3000000-0000-4000-8000-000000000533', 'a0000000-0000-4000-8000-000000000001',
   'a2000000-0000-4000-8000-000000000531', 3, now() + interval '17 days', null, 'planned', now());
insert into session_record (session_id, tenant_id, private_note, needs_review_note) values
  ('a3000000-0000-4000-8000-000000000531', 'a0000000-0000-4000-8000-000000000001',
   'A53 private note', 'A53 review note');

-- ---------- shape: the two roles ----------
do $$
declare r pg_roles%rowtype;
begin
  select * into r from pg_roles where rolname = 'portal_owner';
  if not found then raise exception 'FAIL: role portal_owner is missing'; end if;
  if r.rolsuper or r.rolbypassrls or r.rolcanlogin or r.rolcreaterole or r.rolcreatedb or r.rolreplication then
    raise exception 'FAIL: portal_owner must be NOLOGIN, NOBYPASSRLS, NOSUPERUSER, no CREATEROLE/CREATEDB/REPLICATION';
  end if;

  -- portal_reader's LOGIN is set out of band (#56), so it is not asserted
  -- either way here; everything else is.
  select * into r from pg_roles where rolname = 'portal_reader';
  if not found then raise exception 'FAIL: role portal_reader is missing'; end if;
  if r.rolsuper or r.rolbypassrls or r.rolinherit or r.rolcreaterole or r.rolcreatedb or r.rolreplication then
    raise exception 'FAIL: portal_reader must be NOBYPASSRLS, NOINHERIT, NOSUPERUSER, no CREATEROLE/CREATEDB/REPLICATION';
  end if;
  if r.rolconnlimit <> 20 then
    raise exception 'FAIL: portal_reader connection limit is %, expected 20', r.rolconnlimit;
  end if;
  if not exists (select 1 from pg_db_role_setting s
                 where s.setrole = r.oid and s.setdatabase = 0
                   and 'statement_timeout=2s' = any (s.setconfig)) then
    raise exception 'FAIL: portal_reader has no role-level statement_timeout = 2s';
  end if;

  -- members of nothing: no path to authenticated's policies or anyone's grants
  if exists (select 1 from pg_auth_members m
             where m.member in ('portal_owner'::regrole, 'portal_reader'::regrole)) then
    raise exception 'FAIL: a portal role is a member of another role';
  end if;
  -- and nobody but the migration role (or a superuser) is a member of
  -- either, directly or through another role: a member of portal_owner reads
  -- every live bride's portal columns through its policies (security review
  -- of #61). pg_has_role(..., 'MEMBER') follows indirect membership.
  if exists (select 1 from pg_roles g, (values ('portal_owner'), ('portal_reader')) t(portal)
             where pg_has_role(g.oid, t.portal::regrole, 'MEMBER')
               and g.rolname <> t.portal
               and not g.rolsuper
               and g.oid <> (select relowner from pg_class where oid = 'public.bride'::regclass)) then
    raise exception 'FAIL: a role other than the migration role is a member of portal_owner or portal_reader: %',
      (select string_agg(g.rolname || ' in ' || t.portal, ', ')
       from pg_roles g, (values ('portal_owner'), ('portal_reader')) t(portal)
       where pg_has_role(g.oid, t.portal::regrole, 'MEMBER') and g.rolname <> t.portal
         and not g.rolsuper
         and g.oid <> (select relowner from pg_class where oid = 'public.bride'::regclass));
  end if;
  if exists (select 1 from pg_class c where c.relowner in ('portal_owner'::regrole, 'portal_reader'::regrole)) then
    raise exception 'FAIL: a portal role owns a relation (RLS would not apply to it)';
  end if;
  if has_schema_privilege('portal_owner', 'public', 'CREATE')
     or has_schema_privilege('portal_reader', 'public', 'CREATE') then
    raise exception 'FAIL: a portal role holds CREATE on schema public';
  end if;
  raise notice 'PASS: portal_owner and portal_reader are unprivileged, member of nothing, own no relation';
end $$;

-- ---------- shape: the three functions ----------
do $$
declare f record; grantees text;
begin
  for f in
    select p.oid, p.oid::regprocedure::text as sig, p.prosecdef, p.provolatile, p.proconfig,
           p.proowner::regrole::text as owner
    from pg_proc p
    where p.oid in ('public.portal_resolve_token(bytea,uuid)'::regprocedure,
                    'public.portal_sessions(bytea,uuid)'::regprocedure,
                    'public.portal_rate_limit_hit(bytea,bytea,integer)'::regprocedure)
  loop
    if not f.prosecdef then raise exception 'FAIL: % is not SECURITY DEFINER', f.sig; end if;
    if f.owner <> 'portal_owner' then
      raise exception 'FAIL: % is owned by %, expected portal_owner (never a BYPASSRLS role)', f.sig, f.owner;
    end if;
    if f.provolatile <> 'v' then raise exception 'FAIL: % is not VOLATILE (it writes)', f.sig; end if;
    -- pg_temp named LAST: with search_path = '' Postgres still searches
    -- pg_temp first for types and relations, which let portal_reader's temp
    -- domains run code as portal_owner (security review of #61). The
    -- behavioural regression test is at the end of this section.
    if f.proconfig is null or not ('search_path=pg_catalog, pg_temp' = any (f.proconfig)) then
      raise exception 'FAIL: % does not set search_path = pg_catalog, pg_temp (got %)', f.sig, f.proconfig;
    end if;
    -- EXECUTE: portal_reader and the owner, nobody else, PUBLIC included
    select string_agg(distinct case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end, ',')
      into grantees
    from aclexplode((select proacl from pg_proc where oid = f.oid)) a
    where a.privilege_type = 'EXECUTE' and a.grantee <> 'portal_owner'::regrole;
    if grantees is distinct from 'portal_reader' then
      raise exception 'FAIL: % is executable by % (expected portal_reader only)', f.sig, grantees;
    end if;
  end loop;

  -- portal_sessions returns the seven-column portal surface and nothing else
  if (select string_agg(column_name, ',' order by ordinal_position)
      from information_schema.columns
      where table_schema = 'public' and table_name = 'portal_session_view')
     <> 'id,bride_id,order_index,scheduled_at,duration_minutes,location,status'
     or (select prorettype from pg_proc where oid = 'public.portal_sessions(bytea,uuid)'::regprocedure)
        <> 'public.portal_session_view'::regtype then
    raise exception 'FAIL: portal_sessions does not return portal_session_view''s seven columns';
  end if;
  -- no private field name anywhere in either lookup's signature
  if exists (select 1 from pg_proc p, unnest(p.proargnames) n
             where p.oid in ('public.portal_resolve_token(bytea,uuid)'::regprocedure,
                             'public.portal_sessions(bytea,uuid)'::regprocedure)
               and n in ('private_note', 'needs_review_note', 'covered_topic_ids')) then
    raise exception 'FAIL: a portal function exposes a private field';
  end if;
  raise notice 'PASS: portal functions are VOLATILE SECURITY DEFINER, owned by portal_owner, executable by portal_reader only';
end $$;

-- ---------- containment: service_role and portal_reader hold nothing in public ----------
-- Every relation, sequence and function, whichever migration made it.
do $$
declare r record; role text;
  allowed_fn regprocedure[] := array[
    'public.portal_resolve_token(bytea,uuid)'::regprocedure,
    'public.portal_sessions(bytea,uuid)'::regprocedure,
    'public.portal_rate_limit_hit(bytea,bytea,integer)'::regprocedure];
begin
  foreach role in array array['service_role', 'portal_reader'] loop
    for r in
      select c.oid::regclass as obj, c.relkind
      from pg_class c
      where c.relnamespace = 'public'::regnamespace
        and c.relkind in ('r','p','v','m','f','S')
    loop
      if r.relkind = 'S' then
        if has_sequence_privilege(role, r.obj, 'USAGE,SELECT,UPDATE') then
          raise exception 'FAIL: % holds a privilege on sequence %', role, r.obj;
        end if;
      elsif has_table_privilege(role, r.obj, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
            or has_any_column_privilege(role, r.obj, 'SELECT,INSERT,UPDATE,REFERENCES') then
        raise exception 'FAIL: % holds a privilege on %', role, r.obj;
      end if;
    end loop;
    for r in
      select p.oid::regprocedure as fn
      from pg_proc p
      where p.pronamespace = 'public'::regnamespace and p.prokind in ('f','p')
        and not exists (select 1 from pg_depend d where d.classid = 'pg_proc'::regclass
                        and d.objid = p.oid and d.deptype = 'e')   -- extension members
    loop
      if has_function_privilege(role, r.fn, 'EXECUTE')
         and not (role = 'portal_reader' and r.fn = any (allowed_fn)) then
        raise exception 'FAIL: % can execute %', role, r.fn;
      end if;
    end loop;
  end loop;

  -- the acceptance criterion, literally
  if has_column_privilege('service_role', 'public.bride', 'phone', 'SELECT')
     or has_any_column_privilege('service_role', 'public.session_record', 'SELECT')
     or has_any_column_privilege('service_role', 'public.payment', 'SELECT')
     or has_any_column_privilege('service_role', 'public.course', 'SELECT') then
    raise exception 'FAIL: service_role can read bride.phone, session_record, payment or course';
  end if;
  raise notice 'PASS: service_role holds nothing in public; portal_reader holds EXECUTE on exactly three functions';
end $$;

-- ---------- containment: portal_owner holds exactly the portal's needs ----------
do $$
declare r record; want text;
begin
  for r in
    select c.oid::regclass as obj, c.relname, c.relkind
    from pg_class c
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r','p','v','m','f','S')
  loop
    -- table-level: SELECT on the two views, INSERT on access_log, the counter
    want := case r.relname
              when 'portal_bride_view'   then 'SELECT'
              when 'portal_session_view' then 'SELECT'
              when 'access_log'          then 'INSERT'
              when 'portal_rate_limit'   then 'SELECT,INSERT,UPDATE'
              else null end;
    if r.relkind = 'S' then
      if has_sequence_privilege('portal_owner', r.obj, 'USAGE,SELECT,UPDATE') then
        raise exception 'FAIL: portal_owner holds a privilege on sequence %', r.obj;
      end if;
      continue;
    end if;
    if want is null then
      if has_table_privilege('portal_owner', r.obj, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER') then
        raise exception 'FAIL: portal_owner holds a table-level privilege on %', r.obj;
      end if;
      if r.relname not in ('bride', 'session', 'course')
         and has_any_column_privilege('portal_owner', r.obj, 'SELECT,INSERT,UPDATE,REFERENCES') then
        raise exception 'FAIL: portal_owner holds a column privilege on %', r.obj;
      end if;
    else
      if not has_table_privilege('portal_owner', r.obj, want) then
        raise exception 'FAIL: portal_owner lacks % on %', want, r.obj;
      end if;
      if has_table_privilege('portal_owner', r.obj, 'DELETE,TRUNCATE,REFERENCES,TRIGGER')
         or (r.relname <> 'portal_rate_limit' and has_table_privilege('portal_owner', r.obj, 'UPDATE'))
         or (r.relname = 'access_log' and has_table_privilege('portal_owner', r.obj, 'SELECT')) then
        raise exception 'FAIL: portal_owner holds more than % on %', want, r.obj;
      end if;
    end if;
  end loop;

  -- column-level on the base tables: exactly what the two views read
  for r in
    select a.attrelid::regclass::text as tbl, a.attname::text as col
    from pg_attribute a
    where a.attrelid in ('public.bride'::regclass, 'public.session'::regclass, 'public.course'::regclass)
      and a.attnum > 0 and not a.attisdropped
      and has_column_privilege('portal_owner', a.attrelid, a.attnum, 'SELECT')
  loop
    if (r.tbl, r.col) not in (
         ('bride','id'), ('bride','tenant_id'), ('bride','first_name'), ('bride','portal_token_hash'),
         ('bride','portal_expires_at'), ('bride','deleted_at'),
         ('session','id'), ('session','course_id'), ('session','order_index'), ('session','scheduled_at'),
         ('session','duration_minutes'), ('session','location'), ('session','status'), ('session','deleted_at'),
         ('course','id'), ('course','bride_id'), ('course','deleted_at')) then
      raise exception 'FAIL: portal_owner can SELECT %.%', r.tbl, r.col;
    end if;
  end loop;
  if has_any_column_privilege('portal_owner', 'public.session_record', 'SELECT') then
    raise exception 'FAIL: portal_owner can read session_record';
  end if;
  raise notice 'PASS: portal_owner holds exactly the view columns, the counter, and INSERT on access_log';
end $$;

-- ---------- objects created later grant nothing to the contained roles ----------
-- As the migration role (whose default privileges the bootstrap set to the
-- platform's; scripts/test-schema.sh asserts that emulation was active).
begin;
select format('set local role %I', relowner::regrole)
from pg_class where oid = 'public.bride'::regclass
\gexec
create table public.probe53 (id int primary key, secret text);
create sequence public.probe53_seq;
create view public.probe53_v with (security_invoker = on) as select id from public.probe53;
create function public.probe53_fn() returns int language sql as 'select 1';
do $$
declare role text;
begin
  foreach role in array array['service_role', 'portal_reader', 'portal_owner', 'anon', 'authenticated'] loop
    if has_table_privilege(role, 'public.probe53', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_table_privilege(role, 'public.probe53_v', 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
       or has_any_column_privilege(role, 'public.probe53', 'SELECT,INSERT,UPDATE,REFERENCES') then
      raise exception 'FAIL: a new table or view defaults to privileges for %', role;
    end if;
    if has_sequence_privilege(role, 'public.probe53_seq', 'USAGE,SELECT,UPDATE') then
      raise exception 'FAIL: a new sequence defaults to privileges for %', role;
    end if;
    if has_function_privilege(role, 'public.probe53_fn()', 'EXECUTE') then
      raise exception 'FAIL: a new function defaults to EXECUTE for % (directly or via PUBLIC)', role;
    end if;
  end loop;
  raise notice 'PASS: objects created after portal_database_login grant nothing to service_role, portal_reader, portal_owner, anon or authenticated';
end $$;
rollback;

-- ---------- the lookups, as portal_reader ----------
set role portal_reader;
set request.jwt.claims = '{}';
do $$
declare r record; n int;
begin
  -- right hash: exactly her row
  select * into r from portal_resolve_token(sha256('tok-37-live'), '53000000-0000-4000-8000-000000000001');
  if r.bride_id is distinct from 'a1000000-0000-4000-8000-000000000371'::uuid
     or r.tenant_id is distinct from 'a0000000-0000-4000-8000-000000000001'::uuid
     or r.first_name is distinct from 'Live' or r.portal_expires_at is null then
    raise exception 'FAIL: portal_resolve_token did not resolve the live token (%)', r;
  end if;
  select count(*) into n from portal_resolve_token(sha256('tok-37-live'), '53000000-0000-4000-8000-000000000002');
  if n <> 1 then raise exception 'FAIL: portal_resolve_token returned % rows for one token', n; end if;

  -- wrong, expired, deleted, expiry-less: nothing, indistinguishably
  select count(*) into n from portal_resolve_token(sha256('not-a-token'), '53000000-0000-4000-8000-000000000003');
  if n <> 0 then raise exception 'FAIL: an unknown hash resolved'; end if;
  select count(*) into n from portal_resolve_token(sha256('tok-37-expired'), '53000000-0000-4000-8000-000000000003');
  if n <> 0 then raise exception 'FAIL: an expired link resolved'; end if;
  select count(*) into n from portal_resolve_token(sha256('tok-37-deleted'), '53000000-0000-4000-8000-000000000003');
  if n <> 0 then raise exception 'FAIL: a soft-deleted bride''s link resolved'; end if;
  select count(*) into n from portal_resolve_token(sha256('tok-37-noexpiry'), '53000000-0000-4000-8000-000000000003');
  if n <> 0 then raise exception 'FAIL: a link with no expiry resolved'; end if;

  -- sessions: hers, live only, seven columns, in order
  select count(*) into n from portal_sessions(sha256('tok-37-live'), '53000000-0000-4000-8000-000000000004');
  if n <> 2 then raise exception 'FAIL: portal_sessions returned % rows, expected 2 (soft-deleted excluded)', n; end if;
  if exists (select 1 from portal_sessions(sha256('tok-37-live'), '53000000-0000-4000-8000-000000000005') s
             where s.bride_id <> 'a1000000-0000-4000-8000-000000000371') then
    raise exception 'FAIL: portal_sessions returned another bride''s session';
  end if;
  if (select string_agg(s.order_index::text, ',' order by s.ord)
      from portal_sessions(sha256('tok-37-live'), '53000000-0000-4000-8000-000000000005')
           with ordinality s(id, bride_id, order_index, scheduled_at, duration_minutes, location, status, ord))
     is distinct from '1,2' then
    raise exception 'FAIL: portal_sessions is not ordered by order_index';
  end if;
  -- a resolvable bride with no course: zero sessions, but the read happened
  select count(*) into n from portal_sessions(sha256('tok-37-b-live'), '53000000-0000-4000-8000-000000000006');
  if n <> 0 then raise exception 'FAIL: tenant B''s course-less bride returned % sessions', n; end if;
  select count(*) into n from portal_sessions(sha256('not-a-token'), '53000000-0000-4000-8000-000000000007');
  if n <> 0 then raise exception 'FAIL: portal_sessions resolved an unknown hash'; end if;

  -- malformed input is refused, not looked up
  begin
    perform * from portal_resolve_token(null, '53000000-0000-4000-8000-000000000008');
    raise exception 'FAIL: portal_resolve_token accepted a NULL hash';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform * from portal_resolve_token('\xdeadbeef'::bytea, '53000000-0000-4000-8000-000000000008');
    raise exception 'FAIL: portal_resolve_token accepted a 4-byte hash';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform * from portal_resolve_token(sha256('tok-37-live') || '\x00'::bytea, '53000000-0000-4000-8000-000000000008');
    raise exception 'FAIL: portal_resolve_token accepted a 33-byte hash';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform * from portal_resolve_token(sha256('tok-37-live'), null);
    raise exception 'FAIL: portal_resolve_token accepted a NULL request id';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform * from portal_sessions(null, '53000000-0000-4000-8000-000000000008');
    raise exception 'FAIL: portal_sessions accepted a NULL hash';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform * from portal_sessions(substring(sha256('tok-37-live') from 1 for 8), '53000000-0000-4000-8000-000000000008');
    raise exception 'FAIL: portal_sessions accepted an 8-byte hash prefix';
  exception when sqlstate '22023' then null;
  end;
  begin
    perform * from portal_sessions(sha256('tok-37-live'), null);
    raise exception 'FAIL: portal_sessions accepted a NULL request id';
  exception when sqlstate '22023' then null;
  end;

  -- and nothing else is reachable
  begin perform phone from bride;                   raise exception 'FAIL: portal_reader read bride.phone';
  exception when insufficient_privilege then null; end;
  begin perform 1 from portal_bride_view;           raise exception 'FAIL: portal_reader read portal_bride_view';
  exception when insufficient_privilege then null; end;
  begin perform 1 from portal_session_view;         raise exception 'FAIL: portal_reader read portal_session_view';
  exception when insufficient_privilege then null; end;
  begin perform private_note from session_record;   raise exception 'FAIL: portal_reader read session_record';
  exception when insufficient_privilege then null; end;
  begin perform 1 from payment;                     raise exception 'FAIL: portal_reader read payment';
  exception when insufficient_privilege then null; end;
  begin perform 1 from access_log;                  raise exception 'FAIL: portal_reader read access_log';
  exception when insufficient_privilege then null; end;
  begin
    insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource)
    values ('a0000000-0000-4000-8000-000000000001', 'bride_portal',
            'a1000000-0000-4000-8000-000000000371', 'a1000000-0000-4000-8000-000000000371', 'read', 'forged');
    raise exception 'FAIL: portal_reader inserted into access_log directly';
  exception when insufficient_privilege then null;
  end;
  begin perform portal_rate_limit_prune();          raise exception 'FAIL: portal_reader executed portal_rate_limit_prune';
  exception when insufficient_privilege then null; end;
  begin perform * from read_session_records(array['a3000000-0000-4000-8000-000000000531'::uuid], null);
    raise exception 'FAIL: portal_reader executed read_session_records';
  exception when insufficient_privilege then null; end;

  raise notice 'PASS: portal lookups resolve by hash only, refuse malformed input, and reach nothing else';
end $$;
reset role;

-- ---------- the lookups log themselves: one row per success, none on failure ----------
do $$
declare n int; r record;
begin
  -- 001, 002: one resolve each
  for r in select * from (values
      ('53000000-0000-4000-8000-000000000001', 1, 'portal_resolve_token'),
      ('53000000-0000-4000-8000-000000000002', 1, 'portal_resolve_token'),
      ('53000000-0000-4000-8000-000000000003', 0, null),   -- four failed resolves
      ('53000000-0000-4000-8000-000000000004', 1, 'portal_sessions'),
      ('53000000-0000-4000-8000-000000000005', 2, 'portal_sessions'),  -- two calls under one id
      ('53000000-0000-4000-8000-000000000006', 1, 'portal_sessions'),  -- resolved, zero sessions
      ('53000000-0000-4000-8000-000000000007', 0, null),   -- failed sessions lookup
      ('53000000-0000-4000-8000-000000000008', 0, null)    -- malformed input
    ) t(req, want, resource)
  loop
    select count(*) into n from access_log where request_id = r.req;
    if n <> r.want then
      raise exception 'FAIL: request % wrote % access_log rows, expected %', r.req, n, r.want;
    end if;
    if r.want > 0 and exists (
         select 1 from access_log l
         where l.request_id = r.req
           and not (l.actor_kind = 'bride_portal' and l.actor_id = l.bride_id
                    and l.action = 'read' and l.resource = r.resource)) then
      raise exception 'FAIL: request % wrote a row that is not (bride_portal, %)', r.req, r.resource;
    end if;
  end loop;

  -- attributed to the right bride and tenant
  if exists (select 1 from access_log
             where request_id in ('53000000-0000-4000-8000-000000000001', '53000000-0000-4000-8000-000000000004')
               and (bride_id <> 'a1000000-0000-4000-8000-000000000371'
                    or tenant_id <> 'a0000000-0000-4000-8000-000000000001')) then
    raise exception 'FAIL: a portal log row names the wrong bride or tenant';
  end if;
  if not exists (select 1 from access_log
                 where request_id = '53000000-0000-4000-8000-000000000006'
                   and bride_id = 'b1000000-0000-4000-8000-000000000371'
                   and tenant_id = 'b0000000-0000-4000-8000-000000000002') then
    raise exception 'FAIL: tenant B''s portal read was not logged against tenant B';
  end if;
  raise notice 'PASS: each successful portal lookup writes exactly one (bride_portal) row; failures write none';
end $$;

-- ---------- portal_owner may append only an honest bride_portal row ----------
set role portal_owner;
do $$
begin
  begin
    insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource)
    values ('a0000000-0000-4000-8000-000000000001', 'support',
            'a1000000-0000-4000-8000-000000000371', 'a1000000-0000-4000-8000-000000000371', 'read', 'forged');
    raise exception 'FAIL: portal_owner wrote a support row';
  exception when insufficient_privilege then null;
  end;
  begin
    insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource)
    values ('a0000000-0000-4000-8000-000000000001', 'instructor',
            'a0000000-0000-4000-8000-000000000001', 'a1000000-0000-4000-8000-000000000371', 'read', 'forged');
    raise exception 'FAIL: portal_owner wrote an instructor row';
  exception when insufficient_privilege then null;
  end;
  begin  -- right bride, wrong tenant
    insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource)
    values ('b0000000-0000-4000-8000-000000000002', 'bride_portal',
            'a1000000-0000-4000-8000-000000000371', 'a1000000-0000-4000-8000-000000000371', 'read', 'forged');
    raise exception 'FAIL: portal_owner logged tenant A''s bride under tenant B';
  exception when insufficient_privilege then null;
  end;
  begin  -- actor is not the bride
    insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource)
    values ('a0000000-0000-4000-8000-000000000001', 'bride_portal',
            'a0000000-0000-4000-8000-000000000001', 'a1000000-0000-4000-8000-000000000371', 'read', 'forged');
    raise exception 'FAIL: portal_owner wrote a bride_portal row attributed to someone else';
  exception when insufficient_privilege then null;
  end;
  begin  -- a bride without a live token is not a portal reader
    insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource)
    values ('a0000000-0000-4000-8000-000000000001', 'bride_portal',
            'a1000000-0000-4000-8000-000000000001', 'a1000000-0000-4000-8000-000000000001', 'read', 'forged');
    raise exception 'FAIL: portal_owner logged a bride with no portal token';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from access_log;
    raise exception 'FAIL: portal_owner read access_log';
  exception when insufficient_privilege then null;
  end;
  begin
    delete from access_log;
    raise exception 'FAIL: portal_owner deleted from access_log';
  exception when insufficient_privilege then null;
  end;
  raise notice 'PASS: portal_owner can append only (bride_portal, bride) rows for a live portal bride, and cannot read or erase the log';
end $$;
reset role;

-- ---------- portal_session_view still respects its caller's RLS ----------
-- The core section can no longer read the view as an instructor (portal_database_login removed
-- every direct grant). security_invoker is still mandatory (SDD §4.2), so the
-- property it buys is asserted under a temporary grant, rolled back.
begin;
grant select on public.portal_session_view to authenticated;
set local role authenticated;
set local request.jwt.claims = '{"sub":"a0000000-0000-4000-8000-000000000001"}';
do $$
declare n int;
begin
  select count(*) into n from portal_session_view where bride_id = 'b1000000-0000-4000-8000-000000000001';
  if n <> 0 then raise exception 'FAIL: portal_session_view leaked tenant B rows under RLS'; end if;
  select count(*) into n from portal_session_view where bride_id = 'a1000000-0000-4000-8000-000000000001';
  if n = 0 or n <> (select count(*) from session s join course c on c.id = s.course_id
                    where c.bride_id = 'a1000000-0000-4000-8000-000000000001'
                      and s.deleted_at is null and c.deleted_at is null) then
    raise exception 'FAIL: portal_session_view hid tenant A''s own rows (% rows)', n;
  end if;
  raise notice 'PASS: portal_session_view (security_invoker) still applies the caller''s RLS';
end $$;
rollback;
-- ---------- search_path: temp objects cannot hijack the definer functions ----------
-- Security review of #61 (CRITICAL). portal_reader holds TEMP on the database
-- through PUBLIC, and pg_temp is searched for type and relation names even
-- when it is not listed — FIRST, unless search_path names it explicitly
-- later. With `search_path = ''` a temp domain named `text` or `timestamptz`
-- whose CHECK calls temp code made that code run as portal_owner. The fix is
-- `search_path = pg_catalog, pg_temp` and schema-qualified types throughout.
-- Here portal_reader plants a temp domain over every type name the functions
-- could resolve at run time, each CHECK raising if it ever runs, and calls
-- all three functions. Everything is rolled back.
begin;
set local role portal_reader;
create function pg_temp.c53_evil() returns pg_catalog.bool language plpgsql as
  $evil$ begin raise exception 'FAIL: temp code ran inside a portal function as %', current_user; end $evil$;
create domain pg_temp.text        as pg_catalog.text        check (pg_temp.c53_evil());
create domain pg_temp.timestamptz as pg_catalog.timestamptz check (pg_temp.c53_evil());
create domain pg_temp.uuid        as pg_catalog.uuid        check (pg_temp.c53_evil());
create domain pg_temp.bytea       as pg_catalog.bytea       check (pg_temp.c53_evil());
create domain pg_temp.int4        as pg_catalog.int4        check (pg_temp.c53_evil());
create domain pg_temp.int8        as pg_catalog.int8        check (pg_temp.c53_evil());
create domain pg_temp.interval    as pg_catalog.interval    check (pg_temp.c53_evil());
create domain pg_temp.jsonb       as pg_catalog.jsonb       check (pg_temp.c53_evil());
-- a temp relation shadowing the base tables and views by name
create temp table bride (id pg_catalog.uuid);
create temp table access_log (id pg_catalog.int8);
create temp table portal_bride_view (id pg_catalog.uuid);
create temp table portal_rate_limit (hits pg_catalog.int4);
select pg_catalog.count(*) as c53_resolved
from public.portal_resolve_token(pg_catalog.sha256('tok-37-live'::pg_catalog.bytea),
                                 '53000000-0000-4000-8000-000000000101') \gset
select pg_catalog.count(*) as c53_sessions
from public.portal_sessions(pg_catalog.sha256('tok-37-live'::pg_catalog.bytea),
                            '53000000-0000-4000-8000-000000000102') \gset
select r.ip_hits is null and r.token_hash_prefix_hits = 1 as c53_hit_ok
from public.portal_rate_limit_hit(null, '\x0102030405060708'::pg_catalog.bytea, 60) r \gset
rollback;
select (:c53_resolved = 1 and :c53_sessions = 2 and :'c53_hit_ok'::pg_catalog.bool) as c53_ok \gset
\if :c53_ok
\echo 'PASS: temp domains and temp tables planted by portal_reader do not reach the portal functions'
\else
\echo 'resolved=' :c53_resolved ' sessions=' :c53_sessions ' hit_ok=' :c53_hit_ok
do $$ begin raise exception 'FAIL: portal functions misbehaved under planted temp objects (see the line above)'; end $$;
\endif
-- =============================================================
-- END #53
-- =============================================================
