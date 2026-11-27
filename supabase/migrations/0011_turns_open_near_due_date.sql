-- A turn can only be completed from 2 days before its due date, and a brand-new
-- chore's first turn is due immediately (not a week after the first tenant joins).
-- CREATE OR REPLACE keeps the existing grants.

create or replace function public.open_next_assignment(p_chore_id uuid)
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
    values (v_c.household_id, v_c.id, v_next,
      -- a chore nobody has ever done is due now; after that, one cadence away
      case when exists (select 1 from public.chore_completions where chore_id = v_c.id)
           then current_date + v_c.frequency_days else current_date end)
    on conflict do nothing;
  end if;

  return v_next;
end;
$$;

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

-- First turns already waiting a week out become due today.
update public.chore_assignments a set due_date = current_date
where a.status = 'pending' and a.due_date > current_date
  and not exists (select 1 from public.chore_completions c where c.chore_id = a.chore_id);
