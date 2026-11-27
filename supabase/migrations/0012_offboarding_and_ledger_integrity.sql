-- Offboarding, locked-down chores, history that can't be cascaded away, private
-- emails, scores summed in the database, and two missing indexes.

-- ── offboarding: a tenant leaves, or the owner removes them ─────────────
-- Their completions stay (it's a ledger). Their open turns go to someone still
-- there, and the invite code rotates so they can't walk back in.
create function public.remove_member(p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_house uuid;
  v_turn record;
begin
  select household_id into v_house from public.profiles where id = p_user for update;
  if auth.uid() is null or v_house is null
     or (p_user <> auth.uid() and not public.is_household_owner(v_house)) then
    raise exception 'You can''t remove that person.' using errcode = 'CW403';
  end if;

  update public.profiles set household_id = null, bathroom_id = null, room_number = null
  where id = p_user;

  -- ponytail: a housemate completing a chore at this very instant could still
  -- hand the new turn to the person leaving; lock the household row in both
  -- functions if that ever shows up.
  for v_turn in
    delete from public.chore_assignments
    where household_id = v_house and assigned_to = p_user and status = 'pending'
    returning chore_id
  loop
    perform public.open_next_assignment(v_turn.chore_id);
  end loop;

  -- ponytail: 8 hex chars from a uuid; a clash with another house is about
  -- one in billions, and the unique constraint turns it into a retryable error.
  update public.households
  set invite_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))
  where id = v_house;
end;
$$;
revoke all on function public.remove_member(uuid) from public, anon;
grant execute on function public.remove_member(uuid) to authenticated;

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
  -- FOR SHARE: remove_member() locks this row FOR UPDATE, so a removal and a
  -- completion by the same person can't interleave.
  select household_id into v_house from public.profiles where id = v_uid for share;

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

  -- A turn opens 2 days before it's due (mirrors OPENS_DAYS_BEFORE in lib/chore-status.ts),
  -- so next week's turn can't be completed for points right after this week's.
  if v_a.due_date > current_date + 2 then
    raise exception 'This one isn''t due yet.' using errcode = 'CW403';
  end if;

  update public.chore_assignments set status = 'done' where id = v_a.id;
  insert into public.chore_completions (household_id, assignment_id, chore_id, user_id, effort_awarded)
  values (v_a.household_id, v_a.id, v_c.id, v_uid, v_c.effort_weight);

  v_next := public.open_next_assignment(v_c.id);

  return jsonb_build_object('status', 'completed', 'next_assignee', v_next);
end;
$$;

-- ── chores are system-managed ───────────────────────────────────────────
-- Members could edit effort_weight / frequency_days / is_active directly.
drop policy "chores updatable by household" on public.chores;
revoke update on public.chores from authenticated, anon;

-- ── never cascade away points history ───────────────────────────────────
-- Removing a bathroom deleted its chore and every completion of it. Now a
-- bathroom with history can't be removed; one without history still can (the
-- trigger clears its unused chore first). NO ACTION rather than RESTRICT so
-- that deleting a whole house still cascades.
alter table public.chores
  drop constraint chores_bathroom_id_fkey,
  add constraint chores_bathroom_id_fkey
    foreign key (bathroom_id) references public.bathrooms (id) on delete no action;

create function public.drop_unused_bathroom_chores()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.chores c
  where c.bathroom_id = old.id
    and not exists (select 1 from public.chore_completions cc where cc.chore_id = c.id);
  return old;
end;
$$;
revoke all on function public.drop_unused_bathroom_chores() from public, anon, authenticated;
create trigger bathrooms_drop_unused_chores
  before delete on public.bathrooms
  for each row execute function public.drop_unused_bathroom_chores();

-- ── emails are not for housemates ───────────────────────────────────────
revoke select on public.profiles from authenticated, anon;
grant select (id, display_name, household_id, bathroom_id, room_number, created_at)
  on public.profiles to authenticated;

-- ── scores summed in the database ───────────────────────────────────────
-- The API returns at most 1000 rows, so summing every completion in the app
-- would silently go wrong. security_invoker keeps the caller's RLS in force.
create view public.member_scores with (security_invoker = true) as
  select household_id, user_id,
         sum(effort_awarded)::int as score,
         count(*)::int as completions
  from public.chore_completions
  group by household_id, user_id;
revoke all on public.member_scores from anon, authenticated;
grant select on public.member_scores to authenticated;

-- ── indexes ─────────────────────────────────────────────────────────────
create index chore_assignments_chore_house_idx on public.chore_assignments (chore_id, household_id);
create index chore_completions_house_time_idx on public.chore_completions (household_id, completed_at desc);

-- ── owner check once per query instead of once per row ──────────────────
alter policy "chores readable by household or owner" on public.chores
  using (household_id = (select public.current_household_id())
         or household_id in (select id from public.households where owner_id = (select auth.uid())));
alter policy "chore_assignments readable by household or owner" on public.chore_assignments
  using (household_id = (select public.current_household_id())
         or household_id in (select id from public.households where owner_id = (select auth.uid())));
alter policy "chore_completions readable by household or owner" on public.chore_completions
  using (household_id = (select public.current_household_id())
         or household_id in (select id from public.households where owner_id = (select auth.uid())));

notify pgrst, 'reload schema';
