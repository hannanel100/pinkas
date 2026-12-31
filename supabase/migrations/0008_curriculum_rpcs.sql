-- =============================================================
-- 0008 — curriculum templates: the functions lib/data/curricula.ts calls,
--        and a tenant-scoped key from a topic to its curriculum
-- Issue #11. Relates to SDD §3.3 (curriculum, curriculum_topic), §1.2 (A2,
-- A3), §4 (RLS), §13 (data layer), ADR-0002, ADR-0004, ADR-0006.
--
-- Expand-only: eight new functions, one unique constraint, and one foreign
-- key replaced by a stricter one. No deployed code path loses anything.
-- =============================================================
--
-- WHY FUNCTIONS
--
-- 1. Reorder must be ONE statement (A2). PostgREST can express "set the same
--    value on many rows" and "upsert", and neither fits: the values differ
--    per row, and curriculum_topic_order_uniq is deferrable, so it cannot be
--    an ON CONFLICT arbiter. One call per row is one transaction per row,
--    and the first swap would violate the constraint at its own commit.
-- 2. Duplicate must be atomic (A3): two calls can leave a curriculum whose
--    topics never arrived, which looks like a finished, empty copy.
-- 3. Adding a topic computes the next order_index from the current maximum;
--    read-then-insert across two calls races with itself.
-- 4. The reads, create, edit and archive are functions for a different
--    reason. A curriculum is a template: it names no bride, so lib/data/
--    declares it `subjects: "none"` and writes no access_log row — and a
--    "none" body is given no database client, only an allowlist of functions
--    (lib/data/context.ts, #60 review). A client that could read `curriculum`
--    could embed course -> bride through it, unlogged. These functions are
--    that allowlist, so none of them may return or read bride data;
--    schema.test.sql asserts that their bodies name no other table.
--
-- WHY security invoker
--
-- As 0002: each runs as the caller, takes no tenant parameter and derives
-- the tenant from auth.uid(), so the RLS policies remain the boundary
-- (invariant 1). The explicit tenant_id predicates are the second,
-- independent mechanism ADR-0006 asks for, not a substitute.
--
-- INTERFACE
--
--   list_curricula(p_include_archived)      -> rows, topic_count included
--   get_curriculum(p_curriculum_id)         -> jsonb document, or null
--   create_curriculum(name, description, default_session_count, default_price)
--   add_curriculum_topic(curriculum_id, title, description, estimated_minutes)
--   update_curriculum_topic(topic_id, title, description, estimated_minutes)
--                                              full replace of the three
--   reorder_curriculum_topics(curriculum_id, topic_ids[])
--   duplicate_curriculum(curriculum_id, name)
--   archive_curriculum(curriculum_id)          idempotent
--
--   Each write returns the uuid it created or changed. No JWT -> 28000. A
--   blank name or title -> 22023. An id that does not exist, is soft-deleted
--   or is another tenant's -> P0002 in every case, so the three cannot be told
--   apart. A reorder whose ids are not exactly the curriculum's live topics,
--   each once -> P0002 too: the caller's list is stale; reload it.
--
-- REORDER
--
--   One UPDATE assigns 1..n from the array. The rows pass through duplicate
--   positions while it runs; the deferred constraint tolerates that and
--   checks the result at commit. Soft-deleted topics still occupy positions
--   (the constraint is not partial), so the same statement places them after
--   the live ones; otherwise a reorder could collide with a topic nobody can
--   see. FOR UPDATE on the curriculum row serialises reorder, add and edit: the
--   list is checked against the set it is applied to, and an edit cannot
--   deadlock with a reorder.
--
-- DUPLICATE
--
--   One statement: new ids, no reference to the source (SDD §3.3), so one
--   snapshot of the source is copied. This is template-to-template and is not
--   ADR-0004's snapshot — a course freezes its curriculum in
--   course.curriculum_snapshot, and nothing here writes to `course`.
--   Archived curricula may be duplicated; the copy is not archived. `material`
--   rows are not copied: storage_path would leave both sharing one file.
--
-- ARCHIVE
--
--   Sets is_archived. Never deletes: course.curriculum_id is ON DELETE SET
--   NULL, so a delete would erase the provenance archiving must keep.
--
-- THE FOREIGN KEY
--
--   curriculum_topic.curriculum_id referenced only an id. Foreign-key checks
--   ignore RLS, so tenant A could insert a topic (under her own tenant_id)
--   into tenant B's curriculum. B could not see it, but it took a position
--   in B's sequence, so B's next add or reorder failed with 23505 for no
--   reason she could find; and success-vs-23503 told A which ids exist. The
--   pair must now agree — the pattern of 0006 point 6, and one of the
--   follow-ups #55 lists. The single-column key is implied by the new one and
--   is dropped: two would make PostgREST's curriculum(curriculum_topic(...))
--   embed ambiguous (PGRST201), which courses.createCourse uses.
--
--   PRE-CHECK, before `supabase db push`, as the migration role. Expect zero:
--
--     select count(*) from public.curriculum_topic t
--       join public.curriculum c on c.id = t.curriculum_id
--      where c.tenant_id <> t.tenant_id;
--
--   Any other answer means the gap was used. Adding the constraint then fails
--   and the whole file rolls back. Do not rewrite tenant_id to make it pass:
--   take it to `database` and `security`.
-- =============================================================

begin;

-- ---------- a topic belongs to its curriculum's tenant ----------
alter table public.curriculum
  add constraint curriculum_id_tenant_key unique (id, tenant_id);
alter table public.curriculum_topic
  add constraint curriculum_topic_curriculum_tenant_fk
  foreign key (curriculum_id, tenant_id) references public.curriculum (id, tenant_id)
  on delete cascade;
alter table public.curriculum_topic
  drop constraint curriculum_topic_curriculum_id_fkey;

-- ---------- reads ----------
create function public.list_curricula(p_include_archived boolean default false)
returns table (
  id                    uuid,
  name                  text,
  description           text,
  default_session_count smallint,
  default_price         text,        -- money travels as a decimal string
  is_archived           boolean,
  topic_count           integer
)
language sql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
  select c.id, c.name, c.description, c.default_session_count,
         c.default_price::text, c.is_archived,
         (select count(*)::integer
            from public.curriculum_topic t
           where t.curriculum_id = c.id
             and t.tenant_id = c.tenant_id
             and t.deleted_at is null)
  from public.curriculum c
  where c.tenant_id = auth.uid()
    and c.deleted_at is null
    and (p_include_archived or not c.is_archived)
  order by c.is_archived, c.created_at, c.id
$fn$;

create function public.get_curriculum(p_curriculum_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
  select jsonb_build_object(
    'id', c.id,
    'name', c.name,
    'description', c.description,
    'default_session_count', c.default_session_count,
    'default_price', c.default_price::text,
    'is_archived', c.is_archived,
    'topics', coalesce(
      (select jsonb_agg(jsonb_build_object(
                'id', t.id,
                'order_index', t.order_index,
                'title', t.title,
                'description', t.description,
                'estimated_minutes', t.estimated_minutes)
              order by t.order_index)
         from public.curriculum_topic t
        where t.curriculum_id = c.id
          and t.tenant_id = c.tenant_id
          and t.deleted_at is null),
      '[]'::jsonb))
  from public.curriculum c
  where c.id = p_curriculum_id
    and c.tenant_id = auth.uid()
    and c.deleted_at is null
$fn$;

-- ---------- create ----------
create function public.create_curriculum(
  p_name                  text,
  p_description           text     default null,
  p_default_session_count smallint default 8,
  p_default_price         numeric  default null
)
returns uuid
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  v_id  uuid;
begin
  if v_uid is null then
    raise exception 'create_curriculum: requires an authenticated caller'
      using errcode = '28000';
  end if;
  if coalesce(btrim(p_name), '') = '' then
    raise exception 'create_curriculum: name is required' using errcode = '22023';
  end if;

  insert into public.curriculum
    (tenant_id, name, description, default_session_count, default_price)
  values
    (v_uid, btrim(p_name), p_description, p_default_session_count, p_default_price)
  returning id into v_id;
  return v_id;
end
$fn$;

-- ---------- topics ----------
create function public.add_curriculum_topic(
  p_curriculum_id     uuid,
  p_title             text,
  p_description       text     default null,
  p_estimated_minutes smallint default null
)
returns uuid
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  v_id  uuid;
begin
  if v_uid is null then
    raise exception 'add_curriculum_topic: requires an authenticated caller'
      using errcode = '28000';
  end if;
  if coalesce(btrim(p_title), '') = '' then
    raise exception 'add_curriculum_topic: title is required' using errcode = '22023';
  end if;

  perform 1 from public.curriculum c
   where c.id = p_curriculum_id and c.tenant_id = v_uid and c.deleted_at is null
     for update;
  if not found then
    raise exception 'add_curriculum_topic: not found' using errcode = 'P0002';
  end if;

  -- Soft-deleted topics keep their positions, so they count towards the max.
  insert into public.curriculum_topic
    (tenant_id, curriculum_id, order_index, title, description, estimated_minutes)
  select v_uid, p_curriculum_id, coalesce(max(t.order_index), 0) + 1,
         btrim(p_title), p_description, p_estimated_minutes
    from public.curriculum_topic t
   where t.curriculum_id = p_curriculum_id
     and t.tenant_id = v_uid
  returning id into v_id;
  return v_id;
end
$fn$;

create function public.update_curriculum_topic(
  p_topic_id          uuid,
  p_title             text,
  p_description       text,
  p_estimated_minutes smallint
)
returns uuid
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  v_id  uuid;
begin
  if v_uid is null then
    raise exception 'update_curriculum_topic: requires an authenticated caller'
      using errcode = '28000';
  end if;
  if coalesce(btrim(p_title), '') = '' then
    raise exception 'update_curriculum_topic: title is required' using errcode = '22023';
  end if;

  -- The curriculum row first, as add and reorder do: locking a topic while a
  -- reorder holds the others can deadlock (40P01).
  perform 1 from public.curriculum c
   where c.id = (select t.curriculum_id from public.curriculum_topic t
                  where t.id = p_topic_id and t.tenant_id = v_uid and t.deleted_at is null)
     and c.tenant_id = v_uid and c.deleted_at is null
     for update;
  if not found then
    raise exception 'update_curriculum_topic: not found' using errcode = 'P0002';
  end if;

  -- Re-checked: the topic may have been deleted while this waited.
  update public.curriculum_topic t
     set title = btrim(p_title),
         description = p_description,
         estimated_minutes = p_estimated_minutes
   where t.id = p_topic_id
     and t.tenant_id = v_uid
     and t.deleted_at is null
  returning t.id into v_id;
  if v_id is null then
    raise exception 'update_curriculum_topic: not found' using errcode = 'P0002';
  end if;
  return v_id;
end
$fn$;

create function public.reorder_curriculum_topics(
  p_curriculum_id uuid,
  p_topic_ids     uuid[]
)
returns uuid
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid     uuid := auth.uid();
  v_given   integer := coalesce(cardinality(p_topic_ids), 0);
  v_live    integer;
  v_matched integer;
begin
  if v_uid is null then
    raise exception 'reorder_curriculum_topics: requires an authenticated caller'
      using errcode = '28000';
  end if;

  perform 1 from public.curriculum c
   where c.id = p_curriculum_id and c.tenant_id = v_uid and c.deleted_at is null
     for update;
  if not found then
    raise exception 'reorder_curriculum_topics: not found' using errcode = 'P0002';
  end if;

  -- As many ids as live topics, and every live topic among them: exactly the
  -- set, each once. A repeat, an omission, a null or a foreign id all fail.
  select count(*), count(*) filter (where t.id = any (p_topic_ids))
    into v_live, v_matched
    from public.curriculum_topic t
   where t.curriculum_id = p_curriculum_id
     and t.tenant_id = v_uid
     and t.deleted_at is null;
  if v_given <> v_live or v_matched <> v_live then
    raise exception 'reorder_curriculum_topics: list does not match the topics'
      using errcode = 'P0002';
  end if;

  -- The one statement (header, REORDER).
  update public.curriculum_topic t
     set order_index = n.position
    from (
      select u.id, u.ord::integer as position
        from unnest(p_topic_ids) with ordinality as u(id, ord)
      union all
      select d.id, v_live + (row_number() over (order by d.order_index))::integer
        from public.curriculum_topic d
       where d.curriculum_id = p_curriculum_id
         and d.tenant_id = v_uid
         and d.deleted_at is not null
    ) as n
   where t.id = n.id
     and t.curriculum_id = p_curriculum_id
     and t.tenant_id = v_uid;
  return p_curriculum_id;
end
$fn$;

-- ---------- duplicate ----------
create function public.duplicate_curriculum(p_curriculum_id uuid, p_name text)
returns uuid
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  v_id  uuid;
begin
  if v_uid is null then
    raise exception 'duplicate_curriculum: requires an authenticated caller'
      using errcode = '28000';
  end if;
  if coalesce(btrim(p_name), '') = '' then
    raise exception 'duplicate_curriculum: name is required' using errcode = '22023';
  end if;

  with copy as (
    insert into public.curriculum
      (tenant_id, name, description, default_session_count, default_price)
    select v_uid, btrim(p_name), c.description, c.default_session_count, c.default_price
      from public.curriculum c
     where c.id = p_curriculum_id
       and c.tenant_id = v_uid
       and c.deleted_at is null
    returning id
  ),
  topics as (
    insert into public.curriculum_topic
      (tenant_id, curriculum_id, order_index, title, description, estimated_minutes)
    select v_uid, copy.id, (row_number() over (order by t.order_index))::integer,
           t.title, t.description, t.estimated_minutes
      from copy
      cross join public.curriculum_topic t
     where t.curriculum_id = p_curriculum_id
       and t.tenant_id = v_uid
       and t.deleted_at is null
  )
  select copy.id into v_id from copy;
  if v_id is null then
    raise exception 'duplicate_curriculum: not found' using errcode = 'P0002';
  end if;
  return v_id;
end
$fn$;

-- ---------- archive ----------
create function public.archive_curriculum(p_curriculum_id uuid)
returns uuid
language plpgsql
volatile
security invoker
set search_path = pg_catalog, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  v_id  uuid;
begin
  if v_uid is null then
    raise exception 'archive_curriculum: requires an authenticated caller'
      using errcode = '28000';
  end if;

  update public.curriculum c
     set is_archived = true
   where c.id = p_curriculum_id
     and c.tenant_id = v_uid
     and c.deleted_at is null
  returning c.id into v_id;
  if v_id is null then
    raise exception 'archive_curriculum: not found' using errcode = 'P0002';
  end if;
  return v_id;
end
$fn$;

comment on function public.reorder_curriculum_topics(uuid, uuid[]) is
  'Rewrites a curriculum''s whole topic order in one UPDATE against the '
  'deferred unique constraint (A2, SDD 3.3, issue #11). The ids must be '
  'exactly the live topics. Security invoker; interface in migration 0008.';
comment on function public.duplicate_curriculum(uuid, text) is
  'Independent copy of a curriculum and its live topics in one statement '
  '(A3, SDD 3.3, issue #11): new ids, no reference to the source. Not the '
  'course snapshot of ADR-0004. Interface in migration 0008.';

-- ---------- grants ----------
-- By name, as 0002: the platform's default privileges grant EXECUTE on new
-- functions to service_role directly, so revoking from PUBLIC is not enough.
revoke execute on function
  public.list_curricula(boolean),
  public.get_curriculum(uuid),
  public.create_curriculum(text, text, smallint, numeric),
  public.add_curriculum_topic(uuid, text, text, smallint),
  public.update_curriculum_topic(uuid, text, text, smallint),
  public.reorder_curriculum_topics(uuid, uuid[]),
  public.duplicate_curriculum(uuid, text),
  public.archive_curriculum(uuid)
from public, anon, service_role;
grant execute on function
  public.list_curricula(boolean),
  public.get_curriculum(uuid),
  public.create_curriculum(text, text, smallint, numeric),
  public.add_curriculum_topic(uuid, text, text, smallint),
  public.update_curriculum_topic(uuid, text, text, smallint),
  public.reorder_curriculum_topics(uuid, uuid[]),
  public.duplicate_curriculum(uuid, text),
  public.archive_curriculum(uuid)
to authenticated;

commit;
