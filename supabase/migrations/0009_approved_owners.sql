-- Only people the app admin has approved can create houses. Everyone else can
-- only join one with an invite code.
--
-- The "admin" is whoever has access to the Supabase SQL editor; there is no
-- admin screen. To approve an owner:
--     insert into public.approved_owners (email) values ('owner@gmail.com');
-- To revoke (does not delete their existing houses):
--     delete from public.approved_owners where email = 'owner@gmail.com';

create table public.approved_owners (
  email text primary key check (email = lower(btrim(email))),
  created_at timestamptz not null default now()
);

-- RLS on with no policies and no grants: the API roles can neither read nor
-- write this table (otherwise a user could approve themselves). It is only
-- reachable from the SQL editor and from is_approved_owner() below.
alter table public.approved_owners enable row level security;
revoke all on public.approved_owners from anon, authenticated;

create function public.is_approved_owner()
returns boolean
language sql
security definer
stable
set search_path = ''
as $$
  select exists (
    select 1
    from public.approved_owners o
    join auth.users u on lower(u.email) = o.email
    where u.id = auth.uid()
  );
$$;
revoke all on function public.is_approved_owner() from public, anon;
grant execute on function public.is_approved_owner() to authenticated;

-- Don't lock out owners that already exist.
insert into public.approved_owners (email)
select distinct lower(btrim(p.email))
from public.households h
join public.profiles p on p.id = h.owner_id
on conflict do nothing;

drop policy if exists "signed-in users can create a household" on public.households;
create policy "approved owners can create a household" on public.households for insert
  to authenticated
  with check (owner_id = (select auth.uid()) and public.is_approved_owner());

-- join_household (0008) + one rule: an approved owner is never a tenant, even
-- before they have created their first house.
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
  if public.is_approved_owner()
     or exists (select 1 from public.households where owner_id = v_uid) then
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

  perform public.ensure_default_chore(v_house, 'kitchen', 'Kitchen cleaning', 4, null);
  perform public.ensure_default_chore(v_house, 'common_area', 'Common area cleaning', 2, null);
  if not v_ensuite then
    perform public.ensure_default_chore(v_house, 'bathroom', v_label || ' cleaning', 3, p_bathroom_id);
  end if;

  return v_house;
end;
$$;
