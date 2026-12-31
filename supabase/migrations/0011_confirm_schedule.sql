-- =============================================================
-- 0011 — confirm_schedule: sessions, course and bride in one transaction
-- Issue #68. Relates to SDD §3.5, §7.5, §12.3, ADR-0002.
--
-- Expand-only (docs/runbooks/migrations.md): one new function. No table, policy
-- or existing function changes, so code already deployed keeps working.
-- =============================================================
--
-- WHY A FUNCTION
--
-- Confirming a schedule writes sessions, course.status and now bride.status.
-- PostgREST cannot span those with one transaction, and half of it is wrong
-- either way: a course on Today whose bride is missing from the active list, or
-- an active bride (the billing metric, PRD §11.2) with nothing confirmed.
--
-- security invoker, no tenant parameter, tenant_id = auth.uid() repeated in
-- every predicate, and a search_path with no writable schema: as in 0009.
--
-- DECISION 1 — WHICH BRIDES BECOME ACTIVE (product owner, #68)
--
--   lead, completed, paused  -> active
--   active                   -> unchanged
--   cancelled                -> unchanged, ALWAYS. Bringing her back is the
--                               instructor's act, never a side effect.
--
-- A cancelled bride does not block the confirmation: the sessions are written
-- and the course becomes active. The answer carries bride_status = 'cancelled',
-- on a retry as well, so a screen can tell her.
--
-- DECISION 2 — ONLY THE CALL THAT TAKES THE COURSE FROM draft TO active
--
-- The bride's status changes in the same transaction as that transition and at
-- no other time. The course status is therefore the record of whether the
-- confirmation was already applied, and no idempotency key is needed. Confirming
-- an already active course again, whether a retry after a lost response or a
-- later change of dates, moves sessions and leaves the bride alone: if she was
-- paused or archived since, that was the instructor's later decision. If the
-- COURSE was completed or cancelled since, the retry is refused outright.
--
-- LOCKS: bride, then course (the order of 0009, so the functions cannot
-- deadlock with each other), then the course's sessions.
--
--   * bride    — a status set at this moment is seen, not overwritten.
--   * course   — FOR UPDATE, so its status cannot change under this call, and a
--                session insert elsewhere (key-share, via the foreign key) waits.
--   * sessions — one being marked done or moved is seen as it ends up. A done
--                session is never rescheduled.
--
-- THIS CLOSES THE RACE 0009 ACCEPTED. Its header, "WHAT THE LOCKS DO NOT
-- COVER", says that confirmSchedule reads the course status and writes sessions
-- in separate requests, so that sessions can land on a course completed in
-- between. An applied migration is not edited; that paragraph is out of date
-- from here on. Confirmation and completion now queue on the bride row:
-- whichever is second sees the first. Completion then counts the new sessions
-- as outstanding, or confirmation is refused.
--
-- Not covered: sessions.reschedule (lib/data/sessions.ts) still reads the
-- course status in one request and inserts a replacement in another, so a
-- replacement can still land on a just-completed course. It is as harmless on
-- Today as 0009 describes, and it touches no status of the course or bride.
--
-- SESSIONS (§7.5), as confirmSchedule did before: at each order index the
-- standing session is the done one, else the planned one. Done and pinned
-- sessions are never touched; a planned, unpinned one is moved; where none
-- stands, one is created with an id generated here. No id is accepted. If an
-- index has several planned sessions, a pinned one counts as standing.
--
-- ERRORS: P0002 for "no such course", "not yours", soft-deleted and "not in a
-- state that allows this" alike, so that a refusal does not reveal existence.
-- 22023 for malformed slots; that is checked before anything is looked up, so it
-- says nothing about the course either.
--
-- ACCESS LOG: not written here. lib/data/courses.ts logs through its wrapper;
-- see "Residual risk" in lib/data/README.md.
-- =============================================================

create function public.confirm_schedule(
  p_course_id        uuid,
  p_order_indices    integer[],
  p_scheduled_at     timestamptz[],            -- same length; one per index
  p_set_location     boolean default false,    -- false: a moved session keeps its own
  p_location         text    default null,
  p_duration_minutes integer default null      -- null: keep its own, 60 for a new one
)
returns table (
  course_id    uuid,
  bride_id     uuid,
  bride_status public.bride_status,
  session_ids  uuid[]                          -- moved or created, in input order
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
  v_ids          uuid[];
begin
  if v_uid is null then
    raise exception 'confirm_schedule: requires an authenticated caller'
      using errcode = '28000';
  end if;

  if p_order_indices is null or p_scheduled_at is null
     or cardinality(p_order_indices) is distinct from cardinality(p_scheduled_at)
     or cardinality(p_order_indices) > 200
     or exists (
       select 1 from unnest(p_order_indices, p_scheduled_at) as t(idx, at)
       where t.idx is null or t.at is null or t.idx not between 1 and 200)
     or (select count(distinct t.idx) from unnest(p_order_indices) as t(idx))
        is distinct from cardinality(p_order_indices)::bigint
  then
    raise exception 'confirm_schedule: malformed slots'
      using errcode = '22023';
  end if;

  select b.id, b.status into v_bride_id, v_bride_status
  from public.bride b
  where b.id = (select c.bride_id from public.course c
                where c.id = p_course_id and c.tenant_id = v_uid and c.deleted_at is null)
    and b.tenant_id = v_uid
    and b.deleted_at is null
  for update;

  select c.status into v_status
  from public.course c
  where c.id = p_course_id
    and c.bride_id = v_bride_id
    and c.tenant_id = v_uid
    and c.deleted_at is null
  for update;

  if v_status is null or v_status not in ('draft', 'active') then
    raise exception 'confirm_schedule: no such course in a confirmable state'
      using errcode = 'P0002';
  end if;

  -- A statement of its own: the next one must start after these locks are held,
  -- to see what the transactions it waited for committed.
  perform 1
  from public.session s
  where s.course_id = p_course_id
    and s.tenant_id = v_uid
    and s.deleted_at is null
  order by s.id
  for update;

  with
  slot as (
    select t.idx, t.at, t.n
    from unnest(p_order_indices, p_scheduled_at) with ordinality as t(idx, at, n)
  ),
  standing as (
    select distinct on (s.order_index) s.id, s.order_index, s.status, s.is_pinned
    from public.session s
    where s.course_id = p_course_id
      and s.tenant_id = v_uid
      and s.deleted_at is null
      and s.status in ('done', 'planned')
    order by s.order_index, (s.status = 'done') desc, s.is_pinned desc, s.created_at, s.id
  ),
  moved as (
    update public.session s
    set scheduled_at     = slot.at,
        location         = case when p_set_location then p_location else s.location end,
        duration_minutes = coalesce(p_duration_minutes, s.duration_minutes)
    from standing
    join slot on slot.idx = standing.order_index
    where s.id = standing.id
      and s.tenant_id = v_uid
      and standing.status = 'planned'
      and not standing.is_pinned
    returning s.id, slot.n
  ),
  added as (
    insert into public.session
      (tenant_id, course_id, order_index, scheduled_at, status, location, duration_minutes)
    select v_uid, p_course_id, slot.idx, slot.at, 'planned',
           case when p_set_location then p_location end,
           coalesce(p_duration_minutes, 60)
    from slot
    where not exists (select 1 from standing where standing.order_index = slot.idx)
    returning id, order_index
  )
  select coalesce(array_agg(w.id order by w.n), '{}') into v_ids
  from (
    select moved.id, moved.n from moved
    union all
    select added.id, slot.n from added join slot on slot.idx = added.order_index
  ) w;

  -- Decision 2: both statuses move here, together, or not at all.
  if v_status = 'draft' then
    update public.course c
    set status = 'active'
    where c.id = p_course_id and c.tenant_id = v_uid;

    if v_bride_status in ('lead', 'completed', 'paused') then
      update public.bride b
      set status = 'active'
      where b.id = v_bride_id and b.tenant_id = v_uid
      returning b.status into v_bride_status;
    end if;
  end if;

  return query select p_course_id, v_bride_id, v_bride_status, v_ids;
end
$fn$;

comment on function public.confirm_schedule(uuid, integer[], timestamptz[], boolean, text, integer) is
  'Writes a confirmed schedule in one transaction (issue #68): moves or creates '
  'the planned sessions, never touching done or pinned ones, and takes a draft '
  'course to active. Only that transition also makes a lead, completed or paused '
  'bride active; a cancelled bride is never changed and is reported in '
  'bride_status. Repeating it creates nothing and changes no status. security '
  'invoker.';

-- Revoked by name as well as from PUBLIC (#31, 0005).
revoke execute on function public.confirm_schedule(uuid, integer[], timestamptz[], boolean, text, integer) from public, anon, service_role;
grant  execute on function public.confirm_schedule(uuid, integer[], timestamptz[], boolean, text, integer) to authenticated;
