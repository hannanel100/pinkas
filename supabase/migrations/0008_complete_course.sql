-- =============================================================
-- 0008 — complete_course / reopen_course, and Today without finished courses
-- Issue #14 (story G2). Relates to SDD §3.5, §8.1, §12.1, ADR-0002.
--
-- Expand-only (docs/runbooks/migrations.md): two new functions, and
-- today_screen redefined with the same signature, document shape and grants.
-- No table changes: course.completed_at has existed since 0001.
-- =============================================================
--
-- WHY FUNCTIONS
--
-- Completion changes two rows, course.status and bride.status, and PostgREST
-- cannot span two updates with one transaction. Half of it is the bad outcome
-- either way round: an archived bride whose course still ranks on Today, or a
-- finished course whose bride still counts as active.
--
-- WHY security invoker
--
-- As in 0002 and 0004: RLS decides which rows exist. There is no tenant
-- parameter; tenant_id = auth.uid() is repeated in each predicate as the second
-- of two independent barriers (SDD §4.3). search_path holds no writable schema,
-- so every name and type outside pg_catalog is schema-qualified.
--
-- DECISION 1 — OUTSTANDING `planned` SESSIONS: refused until acknowledged
--
-- She may finish early by agreement, so completion is never forbidden. It is
-- also never silent: with N planned sessions the call changes nothing and
-- answers ('outstanding', N), unless p_acknowledged_outstanding >= N. The
-- acknowledgement is the NUMBER she was shown, not a boolean, so agreeing to
-- one leftover session cannot cover three that appeared since. It is a count
-- and not a list of ids: if one session was held and another added in between,
-- the number still matches and the call goes through.
--
-- The leftover sessions are not touched: not cancelled, not marked done. They
-- stay `planned` on a completed course, which is the record that they were
-- never held. That keeps both PRD §12 readings computable:
--
--   every session held   : completed course, no live session still `planned`
--   finished in time     : that, and the last `done` session on or before the
--                          deadline
--
-- completed_at is when she pressed the button, possibly weeks after the last
-- session. It is not the date teaching finished; do not use it as one.
--
-- DECISION 2 — REVERSIBLE: reopen_course undoes the course, not every status
--
-- A wrong tap must not strand a bride in the archive. Since completion alters
-- no session, reopening restores the COURSE as it was: `active`, completed_at
-- null, and it ranks on Today again. For the BRIDE it is not an exact inverse:
-- an archived bride returns to `active` even if she was a `lead` or `paused`
-- before. That is not remembered; an open course makes her active.
--
-- A `cancelled` bride is outside both. Completing her course does not archive
-- her, which would count her as someone who finished, and so reopening it never
-- finds her archived and never makes her active.
--
-- MORE THAN ONE COURSE
--
-- The bride is archived only when this was her last open course. While another
-- is `draft` or `active` she stays where she is: archiving her would hide her
-- from the active list, and from the billing count (PRD §11.2), while her
-- other course went on producing risk. Both functions lock the bride row first,
-- so two courses completed at the same moment cannot each see the other as open.
--
-- Because of that rule a stray draft (a double-tapped "create course") holds
-- her out of the archive. The archive check therefore also runs when the course
-- is already completed: once the draft is gone, completing again archives her.
--
-- WHAT THE LOCKS DO NOT COVER
--
-- confirmSchedule (lib/data/courses.ts) reads the course status, then writes
-- sessions in a separate request. If completion commits between the two, those
-- `planned` sessions land on a completed course, unacknowledged. Accepted: the
-- course ranks nowhere, today_screen (below) ignores them, a repeated call
-- reports them in outstanding_sessions, and reopening brings them back.
--
-- ERRORS: P0002 for "no such course", "not yours" and "not in a state that
-- allows this" alike, as upsert_session_record does. Retrying a call that
-- already succeeded succeeds again and never moves completed_at; the one thing
-- it may still change is to archive the bride, as above.
--
-- ACCESS LOG: not written here. lib/data/courses.ts logs through its wrapper,
-- as every other mutation does; see "Residual risk" in lib/data/README.md.
-- =============================================================

create function public.complete_course(
  p_course_id                uuid,
  p_acknowledged_outstanding integer default 0
)
returns table (
  course_id            uuid,
  bride_id             uuid,
  outcome              text,     -- 'completed' | 'outstanding'
  outstanding_sessions integer,
  bride_status         public.bride_status
)
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid          uuid := auth.uid();
  v_bride_id     uuid;
  v_bride_status public.bride_status;
  v_status       public.course_status;
  v_outstanding  integer;
begin
  if v_uid is null then
    raise exception 'complete_course: requires an authenticated caller'
      using errcode = '28000';
  end if;

  -- Bride before course, in both functions: serialises her courses.
  select b.id, b.status into v_bride_id, v_bride_status
  from public.bride b
  where b.id = (select c.bride_id from public.course c
                where c.id = p_course_id and c.tenant_id = v_uid and c.deleted_at is null)
    and b.tenant_id = v_uid
    and b.deleted_at is null
  for update;

  -- FOR UPDATE also waits for a session insert in flight on this course (its
  -- foreign key holds a key-share lock), so the count below includes it.
  select c.status into v_status
  from public.course c
  where c.id = p_course_id
    and c.bride_id = v_bride_id
    and c.tenant_id = v_uid
    and c.deleted_at is null
  for update;

  if v_status is null or v_status not in ('active', 'completed') then
    raise exception 'complete_course: no such course in a completable state'
      using errcode = 'P0002';
  end if;

  select count(*)::integer into v_outstanding
  from public.session s
  where s.course_id = p_course_id
    and s.tenant_id = v_uid
    and s.status = 'planned'
    and s.deleted_at is null;

  if v_status = 'active' then
    if v_outstanding > coalesce(p_acknowledged_outstanding, 0) then
      return query select p_course_id, v_bride_id, 'outstanding'::text, v_outstanding, v_bride_status;
      return;
    end if;

    update public.course c
    set status = 'completed', completed_at = now()
    where c.id = p_course_id and c.tenant_id = v_uid;
  end if;

  -- Reached for an already completed course too (see MORE THAN ONE COURSE).
  -- Never from `cancelled`: she did not finish.
  if v_bride_status in ('lead', 'active', 'paused') and not exists (
    select 1 from public.course o
    where o.bride_id = v_bride_id
      and o.tenant_id = v_uid
      and o.id <> p_course_id
      and o.status in ('draft', 'active')
      and o.deleted_at is null
  ) then
    update public.bride b
    set status = 'completed'
    where b.id = v_bride_id and b.tenant_id = v_uid
    returning b.status into v_bride_status;
  end if;

  return query select p_course_id, v_bride_id, 'completed'::text, v_outstanding, v_bride_status;
end
$fn$;

comment on function public.complete_course(uuid, integer) is
  'Completes an active course and, when it was her last open one, archives the '
  'bride unless she is cancelled - one transaction (G2, issue #14). With planned sessions left it changes '
  'nothing and returns outcome ''outstanding'' unless the caller acknowledges '
  'that many; it never alters a session. Repeating it never moves completed_at. security '
  'invoker. Undone by reopen_course.';

create function public.reopen_course(p_course_id uuid)
returns table (
  course_id    uuid,
  bride_id     uuid,
  bride_status public.bride_status
)
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid          uuid := auth.uid();
  v_bride_id     uuid;
  v_bride_status public.bride_status;
  v_status       public.course_status;
begin
  if v_uid is null then
    raise exception 'reopen_course: requires an authenticated caller'
      using errcode = '28000';
  end if;

  select b.id, b.status into v_bride_id, v_bride_status
  from public.bride b
  where b.id = (select c.bride_id from public.course c
                where c.id = p_course_id and c.tenant_id = v_uid and c.deleted_at is null)
    and b.tenant_id = v_uid
    and b.deleted_at is null
  for update;

  -- The bride lock already serialises this against complete_course; this one is
  -- for any other writer of course.status between this read and the update.
  select c.status into v_status
  from public.course c
  where c.id = p_course_id
    and c.bride_id = v_bride_id
    and c.tenant_id = v_uid
    and c.deleted_at is null
  for update;

  if v_status is null or v_status not in ('active', 'completed') then
    raise exception 'reopen_course: no such course in a reopenable state'
      using errcode = 'P0002';
  end if;

  if v_status = 'completed' then
    update public.course c
    set status = 'active', completed_at = null
    where c.id = p_course_id and c.tenant_id = v_uid;

    -- Only out of the archive: a status she set since then is left alone.
    if v_bride_status = 'completed' then
      update public.bride b
      set status = 'active'
      where b.id = v_bride_id and b.tenant_id = v_uid
      returning b.status into v_bride_status;
    end if;
  end if;

  return query select p_course_id, v_bride_id, v_bride_status;
end
$fn$;

comment on function public.reopen_course(uuid) is
  'Undoes complete_course (G2, issue #14): the course is active again with '
  'completed_at null, its sessions never having been altered. An archived bride '
  'returns to active, whatever she was before; any other bride status is left '
  'alone. security invoker.';

-- Revoked by name as well as from PUBLIC: Supabase's default privileges can
-- grant EXECUTE on new public functions directly (#31, 0005).
revoke execute on function public.complete_course(uuid, integer) from public, anon, service_role;
revoke execute on function public.reopen_course(uuid)            from public, anon, service_role;
grant  execute on function public.complete_course(uuid, integer) to authenticated;
grant  execute on function public.reopen_course(uuid)            to authenticated;

-- ---------- today_screen: a finished course has no upcoming sessions ----------
-- course_risk already reads active courses only, so the risk list needs no
-- change. `sessions_today` did not look at the course at all: a leftover
-- `planned` session of a completed course (decision 1 leaves them in place)
-- would have been listed as a meeting happening today, reminder button
-- included. The same held for a cancelled course.
--
-- The body is 0004's, verbatim, plus the one predicate marked #14. A session
-- already `done` today stays listed: it did happen, including the one after
-- which she completed the course. An unpaid balance on a completed course still
-- counts, unchanged. Signature and document shape are 0004's; `create or
-- replace` keeps its grants.
create or replace function public.today_screen(p_today date, p_request_id text)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = public, pg_temp
as $fn$
declare
  v_uid    uuid := auth.uid();
  v_claims text := current_setting('request.jwt.claims', true);
  v_doc    jsonb;
begin
  if v_uid is null then
    raise exception 'today_screen: requires an authenticated caller'
      using errcode = '28000';
  end if;

  -- Fail closed on an impersonated session (#7 A′): this function can only
  -- log as 'instructor', and a support read must never be recorded as one.
  if coalesce(v_claims, '') <> '' and (v_claims::jsonb ? 'impersonated_by') then
    raise exception 'today_screen: refuses impersonated sessions; support reads must be logged as support'
      using errcode = '42501';
  end if;

  if p_today is null then
    raise exception 'today_screen: p_today is required (the caller''s Asia/Jerusalem civil date)'
      using errcode = '22023';
  end if;

  -- request_id is what ties this read's fan-out together in the log; a read
  -- that cannot be correlated is not one the log can explain later. It must be
  -- a uuid and nothing else: the log holds identifiers, never content.
  if p_request_id is null
     or p_request_id !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'today_screen: p_request_id must be a uuid (8-4-4-4-12 hex)'
      using errcode = '22023';
  end if;

  with
  cur as (
    select coalesce(
      (select i.currency from instructor i where i.id = v_uid), 'ILS')::text as currency
  ),
  risk as (
    select r.course_id, r.bride_id,
           b.first_name, b.last_name,
           r.sessions_remaining, r.sessions_done,
           r.last_done_at, jerusalem_date(r.last_done_at) as last_done_on,
           r.stale_cancellations, r.target_end_date, r.wedding_date
    from course_risk(p_today) r
    join bride b on b.id = r.bride_id
  ),
  todays as (
    select s.id as session_id, s.course_id, c.bride_id,
           b.first_name, b.last_name, b.phone,
           s.order_index, s.scheduled_at, s.duration_minutes, s.location, s.status
    from session s
    join course c on c.id = s.course_id
    join bride  b on b.id = c.bride_id
    where s.deleted_at is null
      and c.deleted_at is null
      and b.deleted_at is null
      and s.status in ('planned', 'done')
      and (s.status = 'done' or c.status in ('draft', 'active'))  -- #14
      -- the Israeli civil day p_today, as a half-open instant range so the
      -- (tenant_id, scheduled_at) index can serve it
      and s.scheduled_at >= (p_today::timestamp       at time zone 'Asia/Jerusalem')
      and s.scheduled_at <  ((p_today + 1)::timestamp at time zone 'Asia/Jerusalem')
  ),
  owed as (
    select c.id as course_id, c.bride_id, c.agreed_price,
           coalesce(sum(p.amount) filter (where p.currency = cur.currency), 0) as paid,
           count(p.id) filter (where p.currency <> cur.currency)              as other_currency
    from course c
    join bride b on b.id = c.bride_id
    cross join cur
    left join payment p
      on p.course_id = c.id
     and p.deleted_at is null
     and p.paid_at <= p_today
    where c.deleted_at is null
      and b.deleted_at is null
      and c.status in ('active', 'completed')
      and c.agreed_price is not null
    group by c.id, c.bride_id, c.agreed_price
  ),
  open_owed as (
    select * from owed where agreed_price - paid > 0
  ),
  subjects as (
    select bride_id from risk
    union
    select bride_id from todays
    union
    select bride_id from open_owed
    union
    -- feeds other_currency_payment_count, even when the course is fully paid
    select bride_id from owed where other_currency > 0
  ),
  logged as (
    insert into access_log (tenant_id, actor_kind, actor_id, bride_id, action, resource, request_id)
    select v_uid, 'instructor', v_uid, s.bride_id, 'read', 'today_screen', lower(p_request_id)
    from subjects s
  )
  select jsonb_build_object(
    'today',    p_today,
    'timezone', 'Asia/Jerusalem',
    'courses', coalesce((
      select jsonb_agg(jsonb_build_object(
               'course_id',           r.course_id,
               'bride_id',            r.bride_id,
               'bride_first_name',    r.first_name,
               'bride_last_name',     r.last_name,
               'sessions_remaining',  r.sessions_remaining,
               'sessions_done',       r.sessions_done,
               'last_done_at',        r.last_done_at,
               'last_done_on',        r.last_done_on,
               'stale_cancellations', r.stale_cancellations,
               'target_end_date',     r.target_end_date,
               'wedding_date',        r.wedding_date)
             order by r.target_end_date nulls last, r.course_id)
      from risk r), '[]'::jsonb),
    'sessions_today', coalesce((
      select jsonb_agg(jsonb_build_object(
               'session_id',       t.session_id,
               'course_id',        t.course_id,
               'bride_id',         t.bride_id,
               'bride_first_name', t.first_name,
               'bride_last_name',  t.last_name,
               'bride_phone',      t.phone,
               'order_index',      t.order_index,
               'scheduled_at',     t.scheduled_at,
               'duration_minutes', t.duration_minutes,
               'location',         t.location,
               'status',           t.status)
             order by t.scheduled_at, t.session_id)
      from todays t), '[]'::jsonb),
    'payments', (
      select jsonb_build_object(
               'currency',                     cur.currency,
               'outstanding_total',
                 (select coalesce(sum(o.agreed_price - o.paid), 0)::numeric(12,2)::text from open_owed o),
               'open_course_count',
                 (select count(*) from open_owed),
               'open_bride_count',
                 (select count(distinct o.bride_id) from open_owed o),
               'other_currency_payment_count',
                 (select coalesce(sum(w.other_currency), 0)::bigint from owed w))
      from cur)
  )
  into v_doc;

  return v_doc;
end
$fn$;
