-- Tied on points, pick whoever holds the fewest open turns. Pending turns don't
-- count as points, so the same newcomer (lowest id) won every tie and could end
-- up holding every chore. Same as 0011 apart from the extra ORDER BY line.
-- Turns already assigned don't move. CREATE OR REPLACE keeps the grants.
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
    (select count(*) from public.chore_assignments a
     where a.household_id = p.household_id and a.assigned_to = p.id and a.status = 'pending'),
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
