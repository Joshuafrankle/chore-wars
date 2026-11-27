-- The cooldown stops someone grabbing extra turns. It must not block a turn the
-- app itself assigned: a sole eligible person got the next turn, saw the button
-- 2 days before it was due, and was refused until day 7.
-- Same as 0012 apart from the "assigned_to <> v_uid" condition.
-- CREATE OR REPLACE keeps the existing grants.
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

  if v_a.assigned_to <> v_uid
     and exists (select 1 from public.chore_completions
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
