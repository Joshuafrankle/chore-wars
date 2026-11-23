-- Default-chore provisioning and "open the next turn" move into the database.
-- Until now ensureChore()/createNextAssignment() ran client-side, which forced
-- chores + chore_assignments to stay INSERTable by any tenant. Now both only
-- happen inside join_household() / complete_assignment() (security definer),
-- so those inserts are revoked and the ledger side of the schema is closed.
--
-- APPLY TOGETHER WITH the app change that drops lib/chores.ts.

-- ── internal helpers: not callable by any API role ──────────────────────
-- Picks the next assignee (lowest total effort; anyone who did this chore
-- within its cadence sorts last, so the "everyone did it recently" fallback is
-- automatic) and opens the turn. Mirrors lib/fairness.ts.
create function public.open_next_assignment(p_chore_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_c public.chores;
  v_next uuid;
begin
  select * into v_c from public.chores where id = p_chore_id;

  select p.id into v_next
  from public.profiles p
  where p.household_id = v_c.household_id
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

  -- on conflict: two tenants joining at once can both get here; the
  -- one-pending-per-chore index makes the loser a no-op instead of an error.
  if v_next is not null then
    insert into public.chore_assignments (household_id, chore_id, assigned_to, due_date)
    values (v_c.household_id, v_c.id, v_next, current_date + v_c.frequency_days)
    on conflict do nothing;
  end if;

  return v_next;
end;
$$;

-- Creates the standing chore if missing (race-safe via chores_one_default_per_scope)
-- and makes sure it has an open turn. The second part also repairs the old gap
-- where a chore created while nobody was eligible (first tenant had an en-suite
-- kitchen) never got an assignment once someone eligible joined.
create function public.ensure_default_chore(
  p_house uuid, p_kind text, p_name text, p_effort int, p_bathroom uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_chore uuid;
begin
  insert into public.chores (household_id, name, effort_weight, frequency_days, default_kind, bathroom_id)
  values (p_house, p_name, p_effort, 7, p_kind, p_bathroom)
  on conflict do nothing;

  select id into v_chore from public.chores
  where household_id = p_house and default_kind = p_kind and bathroom_id is not distinct from p_bathroom;

  if not exists (select 1 from public.chore_assignments where chore_id = v_chore and status = 'pending') then
    perform public.open_next_assignment(v_chore);
  end if;
end;
$$;

revoke all on function public.open_next_assignment(uuid) from public, anon, authenticated;
revoke all on function public.ensure_default_chore(uuid, text, text, int, uuid) from public, anon, authenticated;

-- ── complete_assignment: same behavior, next-turn logic now shared ──────
-- (CREATE OR REPLACE keeps the existing grants.)
create or replace function public.complete_assignment(p_assignment_id uuid)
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

  select * into v_a from public.chore_assignments
  where id = p_assignment_id and household_id = v_house
  for update;
  if not found then raise exception 'That chore couldn''t be found.' using errcode = 'CW404'; end if;

  if v_a.status = 'done' then
    if exists (select 1 from public.chore_completions
               where assignment_id = v_a.id and user_id = v_uid) then
      return jsonb_build_object('status', 'already_completed');
    end if;
    raise exception 'That chore isn''t waiting to be done anymore.' using errcode = 'CW409';
  end if;

  select * into v_c from public.chores where id = v_a.chore_id;

  if exists (select 1 from public.chore_completions
             where chore_id = v_c.id and user_id = v_uid
               and completed_at > now() - make_interval(days => v_c.frequency_days)) then
    raise exception 'You already did this one recently - let someone else take this turn.'
      using errcode = 'CW403';
  end if;

  update public.chore_assignments set status = 'done' where id = v_a.id;
  insert into public.chore_completions (household_id, assignment_id, chore_id, user_id, effort_awarded)
  values (v_a.household_id, v_a.id, v_c.id, v_uid, v_c.effort_weight);

  v_next := public.open_next_assignment(v_c.id);

  return jsonb_build_object('status', 'completed', 'next_assignee', v_next);
end;
$$;

-- ── join_household: now also provisions the house's standing chores ─────
create or replace function public.join_household(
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
  v_label text;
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

  if not v_ensuite then
    select label into v_label from public.bathrooms where id = p_bathroom_id and household_id = v_house;
    if v_label is null then raise exception 'Pick a bathroom from this house.' using errcode = 'CW400'; end if;
  end if;

  update public.profiles
  set household_id = v_house,
      room_number = p_room_number,
      bathroom_id = case when v_ensuite then null else p_bathroom_id end,
      display_name = left(btrim(p_display_name), 40)
  where id = v_uid and household_id is null;
  if not found then raise exception 'You''re already in a house.' using errcode = 'CW409'; end if;

  -- Profile is updated first: the assignee pick reads the new member.
  perform public.ensure_default_chore(v_house, 'kitchen', 'Kitchen cleaning', 4, null);
  perform public.ensure_default_chore(v_house, 'common_area', 'Common area cleaning', 2, null);
  if not v_ensuite then
    perform public.ensure_default_chore(v_house, 'bathroom', v_label || ' cleaning', 3, p_bathroom_id);
  end if;

  return v_house;
end;
$$;

-- ── close the last client-side writes on chore tables ───────────────────
drop policy "chores writable by household" on public.chores;
drop policy "chore_assignments writable by household" on public.chore_assignments;
revoke insert, delete on public.chores from authenticated, anon;
revoke insert on public.chore_assignments from authenticated, anon;
-- chores UPDATE is still open to members (effort_weight/frequency_days are
-- editable directly). Nothing in the app edits chores; revoke it too once
-- you're sure that stays true.
