-- Tenant-isolation + concurrency hardening.
--
-- APPLY TOGETHER WITH the app changes (joinHousehold -> join_household RPC,
-- /api/chores/[id]/complete -> complete_assignment RPC, join page ->
-- preview_household RPC). Applied alone this breaks join + complete on purpose:
-- those paths relied on direct table writes this migration revokes.
--
-- Threat model: the browser holds the publishable key + the user's JWT, so a
-- tenant can call PostgREST directly and skip every check in Next.js. RLS,
-- column privileges and SECURITY DEFINER functions are the only boundary.

-- ── 1. Self-join hole ────────────────────────────────────────────────────
-- Old policy let a user UPDATE any column of their own profile, including
-- household_id -> anyone could join any house with no invite code, then read
-- and write all of its data. Joining now goes through join_household().
revoke update on public.profiles from authenticated, anon;
grant update (display_name) on public.profiles to authenticated;

-- ── 2. Stop leaking every house + invite code to every signed-in user ───
drop policy if exists "households are readable by any signed-in user" on public.households;
drop policy if exists "bathrooms are readable by any signed-in user" on public.bathrooms;
drop policy if exists "rooms are readable by any signed-in user" on public.rooms;

-- Uncorrelated subqueries wrapped in (select ...) are evaluated once per
-- statement (InitPlan), not once per row.
create policy "households readable by members and owner" on public.households for select
  to authenticated
  using (id = (select public.current_household_id()) or owner_id = (select auth.uid()));

-- These three had NO update/delete policy: updateHousehold, deleteHousehold and
-- removeBathroom silently matched 0 rows and still redirected as if they worked.
create policy "owners update their households" on public.households for update
  to authenticated
  using (owner_id = (select auth.uid())) with check (owner_id = (select auth.uid()));
create policy "owners delete their households" on public.households for delete
  to authenticated
  using (owner_id = (select auth.uid()));

create policy "bathrooms readable by members and owner" on public.bathrooms for select
  to authenticated
  using (household_id = (select public.current_household_id()) or public.is_household_owner(household_id));
create policy "owners delete their households' bathrooms" on public.bathrooms for delete
  to authenticated
  using (public.is_household_owner(household_id));

create policy "rooms readable by members and owner" on public.rooms for select
  to authenticated
  using (household_id = (select public.current_household_id()) or public.is_household_owner(household_id));

-- Pre-join lookup, replacing the open SELECTs: code in -> only what the
-- onboarding form needs out. Also fixes the form's "taken rooms" list, which
-- always came back empty because non-members can't read profiles.
create function public.preview_household(p_invite_code text)
returns jsonb
language sql
security definer
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'id', h.id,
    'name', h.name,
    'bathrooms', (
      select coalesce(jsonb_agg(jsonb_build_object('id', b.id, 'label', b.label) order by b.label), '[]')
      from public.bathrooms b where b.household_id = h.id),
    'rooms', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'room_number', r.room_number,
        'has_ensuite_bathroom', r.has_ensuite_bathroom,
        'has_ensuite_kitchen', r.has_ensuite_kitchen,
        'taken', exists (select 1 from public.profiles p
                         where p.household_id = h.id and p.room_number = r.room_number)
      ) order by r.room_number), '[]')
      from public.rooms r where r.household_id = h.id)
  )
  from public.households h
  where h.invite_code = upper(btrim(p_invite_code));
$$;

create function public.join_household(
  p_invite_code text, p_display_name text, p_room_number int, p_bathroom_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_house uuid;
  v_ensuite boolean;
begin
  if v_uid is null then raise exception 'Not signed in.' using errcode = '28000'; end if;
  if exists (select 1 from public.households where owner_id = v_uid) then
    raise exception 'Owners can''t join a house as a tenant.' using errcode = 'CW403';
  end if;

  select id into v_house from public.households where invite_code = upper(btrim(p_invite_code));
  if v_house is null then raise exception 'No house found with that code.' using errcode = 'CW404'; end if;

  select has_ensuite_bathroom into v_ensuite
  from public.rooms where household_id = v_house and room_number = p_room_number;
  if not found then raise exception 'That room doesn''t exist.' using errcode = 'CW404'; end if;

  if not v_ensuite and not exists (
    select 1 from public.bathrooms where id = p_bathroom_id and household_id = v_house
  ) then
    raise exception 'Pick a bathroom from this house.' using errcode = 'CW400';
  end if;

  -- household_id is null guard = can't hop houses; the (household_id,
  -- room_number) unique constraint raises 23505 if the room was just taken.
  update public.profiles
  set household_id = v_house,
      room_number = p_room_number,
      bathroom_id = case when v_ensuite then null else p_bathroom_id end,
      display_name = left(btrim(p_display_name), 40)
  where id = v_uid and household_id is null;
  if not found then raise exception 'You''re already in a house.' using errcode = 'CW409'; end if;

  return v_house;
end;
$$;

-- ── 3. The points ledger is write-only through complete_assignment() ───
-- Before: any tenant could INSERT chore_completions (any user_id, any
-- effort_awarded) or UPDATE history/assignments straight through PostgREST,
-- bypassing the cooldown that only existed in the Next route.
drop policy "chore_completions writable by household" on public.chore_completions;
drop policy "chore_completions updatable by household" on public.chore_completions;
drop policy "chore_assignments updatable by household" on public.chore_assignments;
revoke insert, update, delete on public.chore_completions from authenticated, anon;
revoke update, delete on public.chore_assignments from authenticated, anon;
-- ponytail: chore_assignments INSERT stays open because ensureChore() still
-- creates the first assignment client-side. Move that into join_household and
-- revoke insert too; members can only create pending turns for their own house.

-- ── 4. Integrity the schema should enforce itself ────────────────────────
-- A row can no longer point at a parent in another household.
alter table public.chores add constraint chores_id_household_key unique (id, household_id);
alter table public.chore_assignments add constraint chore_assignments_id_household_key unique (id, household_id);
alter table public.chore_assignments
  add constraint chore_assignments_chore_same_household
  foreign key (chore_id, household_id) references public.chores (id, household_id) on delete cascade;
alter table public.chore_completions
  add constraint chore_completions_assignment_same_household
  foreign key (assignment_id, household_id) references public.chore_assignments (id, household_id) on delete cascade;

-- At most one open turn per chore; at most one completion per assignment (the
-- ledger-level idempotency backstop); one default chore per (house, kind, bathroom)
-- so two tenants joining at once can't both "ensure" a second Kitchen chore.
-- (Fails if existing data already violates them -- dedupe first.)
create unique index chore_assignments_one_pending_per_chore
  on public.chore_assignments (chore_id) where status = 'pending';
create unique index chore_completions_one_per_assignment
  on public.chore_completions (assignment_id);
create unique index chores_one_default_per_scope
  on public.chores (household_id, default_kind, coalesce(bathroom_id, '00000000-0000-0000-0000-000000000000'))
  where default_kind is not null;

-- ── 5. Indexes for the queries the app actually runs ─────────────────────
create index chore_completions_cooldown_idx on public.chore_completions (chore_id, user_id, completed_at desc);
create index chore_completions_scores_idx on public.chore_completions (household_id, user_id) include (effort_awarded);
create index chore_assignments_household_status_idx on public.chore_assignments (household_id, status);
create index chores_household_kind_idx on public.chores (household_id, default_kind, bathroom_id);
create index bathrooms_household_idx on public.bathrooms (household_id);
create index profiles_bathroom_idx on public.profiles (bathroom_id);

-- Same InitPlan treatment for the remaining hot read policies.
alter policy "chores readable by household or owner" on public.chores
  using (household_id = (select public.current_household_id()) or public.is_household_owner(household_id));
alter policy "chore_assignments readable by household or owner" on public.chore_assignments
  using (household_id = (select public.current_household_id()) or public.is_household_owner(household_id));
alter policy "chore_completions readable by household or owner" on public.chore_completions
  using (household_id = (select public.current_household_id()) or public.is_household_owner(household_id));

-- ── 6. complete_assignment: one transaction, row-locked, idempotent ─────
create function public.complete_assignment(p_assignment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_house uuid;
  v_a public.chore_assignments;
  v_c public.chores;
  v_next uuid;
begin
  if v_uid is null then raise exception 'Not signed in.' using errcode = '28000'; end if;
  select household_id into v_house from public.profiles where id = v_uid;

  -- Tenant check and row lock in one statement. A concurrent completer blocks
  -- here until we commit, then sees status = 'done' instead of racing us.
  select * into v_a from public.chore_assignments
  where id = p_assignment_id and household_id = v_house
  for update;
  if not found then raise exception 'That chore couldn''t be found.' using errcode = 'CW404'; end if;

  if v_a.status = 'done' then
    -- Retry of a request whose response was lost = success, not an error.
    if exists (select 1 from public.chore_completions
               where assignment_id = v_a.id and user_id = v_uid) then
      return jsonb_build_object('status', 'already_completed');
    end if;
    raise exception 'That chore isn''t waiting to be done anymore.' using errcode = 'CW409';
  end if;

  select * into v_c from public.chores where id = v_a.chore_id;

  -- Anti-farming cooldown, now inside the same transaction as the write.
  if exists (select 1 from public.chore_completions
             where chore_id = v_c.id and user_id = v_uid
               and completed_at > now() - make_interval(days => v_c.frequency_days)) then
    raise exception 'You already did this one recently - let someone else take this turn.'
      using errcode = 'CW403';
  end if;

  update public.chore_assignments set status = 'done' where id = v_a.id;
  insert into public.chore_completions (household_id, assignment_id, chore_id, user_id, effort_awarded)
  values (v_a.household_id, v_a.id, v_c.id, v_uid, v_c.effort_weight);

  -- Next turn: lowest total effort wins; anyone who did this chore within its
  -- cadence sorts last (boolean false < true), so the old "drop the exclusion if
  -- nobody's left" fallback is automatic. Mirrors lib/fairness.ts + createNextAssignment.
  select p.id into v_next
  from public.profiles p
  where p.household_id = v_a.household_id
    and (v_c.bathroom_id is null or p.bathroom_id = v_c.bathroom_id)
    and not (v_c.default_kind = 'kitchen' and exists (
      select 1 from public.rooms r
      where r.household_id = p.household_id and r.room_number = p.room_number and r.has_ensuite_kitchen))
  order by
    exists (select 1 from public.chore_completions cc
            where cc.chore_id = v_c.id and cc.user_id = p.id
              and cc.completed_at > now() - make_interval(days => v_c.frequency_days)),
    (select coalesce(sum(cc.effort_awarded), 0) from public.chore_completions cc
     where cc.household_id = p.household_id and cc.user_id = p.id),
    p.id
  limit 1;

  if v_next is not null then
    insert into public.chore_assignments (household_id, chore_id, assigned_to, due_date)
    values (v_a.household_id, v_c.id, v_next, current_date + v_c.frequency_days);
  end if;

  return jsonb_build_object('status', 'completed', 'next_assignee', v_next);
end;
$$;

-- Postgres grants EXECUTE to PUBLIC by default, and Supabase exposes every
-- public-schema function as an RPC -- including to anon.
revoke all on function public.complete_assignment(uuid) from public, anon;
revoke all on function public.join_household(text, text, int, uuid) from public, anon;
revoke all on function public.preview_household(text) from public, anon;
revoke all on function public.household_member_count(uuid) from public, anon;
revoke all on function public.current_household_id() from public, anon;
revoke all on function public.is_household_owner(uuid) from public, anon;
grant execute on function public.complete_assignment(uuid) to authenticated;
grant execute on function public.join_household(text, text, int, uuid) to authenticated;
grant execute on function public.preview_household(text) to authenticated;
grant execute on function public.household_member_count(uuid) to authenticated;
grant execute on function public.current_household_id() to authenticated;
grant execute on function public.is_household_owner(uuid) to authenticated;
