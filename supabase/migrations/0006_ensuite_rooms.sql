-- Rooms become real rows (like bathrooms already are) instead of just a
-- number cap, so an owner can mark a specific room as having its own
-- attached bathroom and/or kitchen — a tenant in that room shouldn't be
-- on the hook for the shared version of whichever they already have.

create table public.rooms (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households (id) on delete cascade,
  room_number int not null,
  has_ensuite_bathroom boolean not null default false,
  has_ensuite_kitchen boolean not null default false,
  created_at timestamptz not null default now(),
  unique (household_id, room_number)
);

alter table public.rooms enable row level security;

-- Readable by anyone signed in, same reasoning as bathrooms/households:
-- a tenant needs to see room options before they've joined.
create policy "rooms are readable by any signed-in user"
  on public.rooms for select
  to authenticated
  using (true);

create policy "owners create their households' rooms" on public.rooms for insert
  to authenticated
  with check (public.is_household_owner(household_id));

create policy "owners update their households' rooms" on public.rooms for update
  to authenticated
  using (public.is_household_owner(household_id))
  with check (public.is_household_owner(household_id));

create policy "owners delete their households' rooms" on public.rooms for delete
  to authenticated
  using (public.is_household_owner(household_id));

-- Backfill: every already-created household gets room rows for 1..room_count
-- so existing houses aren't missing rows the new feature expects.
insert into public.rooms (household_id, room_number)
select h.id, gs.n
from public.households h
cross join lateral generate_series(1, h.room_count) as gs(n)
on conflict (household_id, room_number) do nothing;
