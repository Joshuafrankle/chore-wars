-- Adversarial tests: two houses, and users who try to cross the line.
-- Run by run.sh after bootstrap.sql + every migration. Any failed t.ok()
-- raises, which aborts the script (ON_ERROR_STOP) and fails the run.

-- ── test helpers (schema t, only ever created in the throwaway DB) ───────
create schema t;
grant usage on schema t to anon, authenticated;
create table t.ids (name text primary key, id uuid not null);
grant select on t.ids to anon, authenticated;

create function t.id(n text) returns uuid language sql stable as $$ select id from t.ids where name = n $$;
-- Become a signed-in user (JWT sub claim + the authenticated role), like PostgREST does.
create function t.as_user(n text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', t.id(n))::text, false);
  set role authenticated;
end $$;
create function t.ok(cond boolean, name text) returns void language plpgsql as $$
begin
  if cond is not true then raise exception 'FAIL: %', name; end if;
  raise notice 'ok - %', name;
end $$;
create function t.fails(stmt text) returns boolean language plpgsql as $$
begin execute stmt; return false; exception when others then return true; end $$;
create function t.sqlstate(stmt text) returns text language plpgsql as $$
begin execute stmt; return 'ok'; exception when others then return sqlstate; end $$;
create function t.affected(stmt text) returns bigint language plpgsql as $$
declare n bigint; begin execute stmt; get diagnostics n = row_count; return n; end $$;
create function t.n(stmt text) returns bigint language plpgsql as $$
declare n bigint; begin execute stmt into n; return n; end $$;

-- ── fixtures (as superuser) ──────────────────────────────────────────────
insert into t.ids select n, gen_random_uuid()
from unnest(array['ownerA','ownerB','ownerC','u1','u2','u3','v1','v2','x',
                  'houseA','houseB','bathA1','bathA2','bathB1']) n;

insert into auth.users (id, email) select id, name || '@test.dev' from t.ids where name in
  ('ownerA','ownerB','ownerC','u1','u2','u3','v1','v2','x');   -- handle_new_user() creates the profiles

insert into public.approved_owners (email) values ('ownera@test.dev'), ('ownerb@test.dev'), ('ownerc@test.dev');

insert into public.households (id, name, invite_code, owner_id, room_count) values
  (t.id('houseA'), 'House A', 'AAAAAA', t.id('ownerA'), 3),
  (t.id('houseB'), 'House B', 'BBBBBB', t.id('ownerB'), 3);
insert into public.bathrooms (id, household_id, label) values
  (t.id('bathA1'), t.id('houseA'), 'Bathroom 1'),
  (t.id('bathA2'), t.id('houseA'), 'Bathroom 2'),
  (t.id('bathB1'), t.id('houseB'), 'Bathroom 1');
insert into public.rooms (household_id, room_number, has_ensuite_bathroom)
select h, n, (h = t.id('houseA') and n = 3)
from unnest(array[t.id('houseA'), t.id('houseB')]) h, generate_series(1, 3) n;

-- ── a stranger (no house) ────────────────────────────────────────────────
select t.as_user('x');
select t.ok(t.fails($q$update public.profiles set household_id = t.id('houseA') where id = t.id('x')$q$),
  'stranger cannot self-join by updating profiles.household_id');
select t.ok(t.n('select count(*) from public.households') = 0, 'stranger cannot enumerate houses / invite codes');
select t.ok(t.n('select count(*) from public.rooms') + t.n('select count(*) from public.bathrooms') = 0,
  'stranger cannot read rooms or bathrooms directly');
select t.ok(public.preview_household('bbbbbb') is not null, 'preview_household resolves a valid code (case-insensitive)');
select t.ok(public.preview_household('ZZZZZZ') is null, 'preview_household returns null for a bad code');
select t.ok(t.sqlstate($q$select public.complete_assignment(gen_random_uuid())$q$) = 'CW404',
  'stranger gets CW404 from complete_assignment');
select t.ok(not public.is_approved_owner(), 'stranger is not an approved owner');
select t.ok(t.fails($q$insert into public.households (name, invite_code, owner_id, room_count)
  values ('Evil House', 'EVIL00', auth.uid(), 1)$q$), 'non-approved user cannot create a house');
select t.ok(t.fails('select * from public.approved_owners'), 'user cannot read the owner allowlist');
select t.ok(t.fails($q$insert into public.approved_owners (email) values ('x@test.dev')$q$), 'user cannot approve themselves');
reset role;

set role anon;
select t.ok(t.sqlstate($q$select public.complete_assignment(gen_random_uuid())$q$) = '42501', 'anon cannot execute complete_assignment');
select t.ok(t.sqlstate($q$select public.preview_household('AAAAAA')$q$) = '42501', 'anon cannot execute preview_household');
select t.ok(t.sqlstate($q$select public.household_member_count(gen_random_uuid())$q$) = '42501', 'anon cannot execute household_member_count');
reset role;

-- ── approved owners ──────────────────────────────────────────────────────
select t.as_user('ownerC');
select t.ok(public.is_approved_owner(), 'allowlisted email is an approved owner (case-insensitive)');
select t.ok(t.affected($q$insert into public.households (name, invite_code, owner_id, room_count)
  values ('C House', 'CCCCCC', auth.uid(), 1)$q$) = 1, 'approved owner can create a house');
select t.ok(t.fails($q$insert into public.households (name, invite_code, owner_id, room_count)
  values ('Spoof', 'SPOOF0', t.id('ownerA'), 1)$q$), 'approved owner cannot create a house in someone else''s name');
reset role;
delete from public.households where invite_code = 'CCCCCC';   -- ownerC must have no house for the next check
select t.as_user('ownerC');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','Owner C',1,t.id('bathA1'))$q$) = 'CW403',
  'approved owner with no house still cannot join as tenant');
reset role;

-- ── joining ──────────────────────────────────────────────────────────────
select t.as_user('ownerA');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','Owner',1,t.id('bathA1'))$q$) = 'CW403', 'owner cannot join as tenant');

select t.as_user('u1');
select t.ok(t.sqlstate($q$select public.join_household('NOPE99','U One',1,null)$q$) = 'CW404', 'bad invite code -> CW404');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','U One',9,t.id('bathA1'))$q$) = 'CW404', 'nonexistent room -> CW404');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','U One',1,null)$q$) = 'CW400', 'shared room needs a bathroom -> CW400');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','U One',1,t.id('bathB1'))$q$) = 'CW400', 'bathroom from another house -> CW400');
select t.ok(public.join_household('aaaaaa', 'U One', 1, t.id('bathA1')) = t.id('houseA'), 'u1 joins house A');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','U One',2,t.id('bathA1'))$q$) = 'CW409', 'already in a house -> CW409');
select t.ok(t.fails($q$update public.profiles set household_id = t.id('houseB') where id = t.id('u1')$q$), 'member cannot hop houses via profiles update');
select t.ok(t.n('select count(*) from public.chores') = 3, 'joining provisioned kitchen + common area + bathroom chores');
select t.ok(t.n($q$select count(*) from public.chore_assignments where status = 'pending' and assigned_to = t.id('u1')$q$) = 3,
  'first tenant holds all three open turns');
select t.ok(t.n($q$select count(*) from public.chore_assignments where status = 'pending' and due_date = current_date$q$) = 3,
  'a new chore''s first turn is due immediately');

select t.as_user('u2');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','U Two',1,t.id('bathA1'))$q$) = '23505', 'taken room -> unique violation');
select t.ok(public.join_household('AAAAAA', 'U Two', 2, t.id('bathA1')) = t.id('houseA'), 'u2 joins house A');

select t.as_user('u3');
select t.ok(public.join_household('AAAAAA', 'U Three', 3, null) = t.id('houseA'), 'u3 joins en-suite room without picking a bathroom');
select t.ok(t.n($q$select count(*) from public.profiles where id = t.id('u3') and bathroom_id is null$q$) = 1, 'en-suite tenant has no shared bathroom');
select t.ok(t.n('select count(*) from public.chores') = 3, 'later joiners did not duplicate the default chores');

select t.as_user('v1');
select t.ok(public.join_household('BBBBBB', 'V One', 1, t.id('bathB1')) = t.id('houseB'), 'v1 joins house B');
select t.as_user('v2');
select t.ok(public.join_household('BBBBBB', 'V Two', 2, t.id('bathB1')) = t.id('houseB'), 'v2 joins house B');
reset role;

insert into t.ids
select 'kitchenA', a.id from public.chore_assignments a join public.chores c on c.id = a.chore_id
where c.household_id = t.id('houseA') and c.default_kind = 'kitchen' and a.status = 'pending';

-- ── tenant of A against house B, and against the ledger ──────────────────
select t.as_user('u1');
select t.ok(t.n($q$select count(*) from public.chores where household_id = t.id('houseB')$q$) = 0, 'A cannot read B chores');
select t.ok(t.n($q$select count(*) from public.profiles where household_id = t.id('houseB')$q$) = 0, 'A cannot read B profiles');
select t.ok(t.n($q$select count(*) from public.chore_assignments where household_id = t.id('houseB')$q$) = 0, 'A cannot read B assignments');
select t.ok(t.affected($q$update public.households set name = 'pwned' where id = t.id('houseA')$q$) = 0, 'tenant cannot rename house');
select t.ok(t.fails($q$insert into public.chore_completions (household_id, assignment_id, chore_id, user_id, effort_awarded)
  select household_id, id, chore_id, assigned_to, 1000 from public.chore_assignments limit 1$q$), 'tenant cannot forge completions');
select t.ok(t.fails($q$update public.chore_assignments set status = 'done'$q$), 'tenant cannot flip assignment status directly');
select t.ok(t.fails($q$insert into public.chore_assignments (household_id, chore_id, assigned_to, due_date)
  select household_id, id, auth.uid(), current_date from public.chores limit 1$q$), 'tenant cannot insert assignments');
select t.ok(t.fails($q$insert into public.chores (household_id, name, effort_weight, frequency_days)
  values (t.id('houseA'), 'free points', 5, 1)$q$), 'tenant cannot insert chores');
select t.ok(t.fails($q$delete from public.chores$q$), 'tenant cannot delete chores');
reset role;

select t.as_user('v1');
select t.ok(t.sqlstate($q$select public.complete_assignment(t.id('kitchenA'))$q$) = 'CW404', 'B tenant cannot complete A assignment (CW404)');
reset role;

-- ── complete_assignment ──────────────────────────────────────────────────
-- u3's room has its own kitchen, u1 is about to be in cooldown -> next must be u2.
update public.rooms set has_ensuite_kitchen = true where household_id = t.id('houseA') and room_number = 3;

select t.as_user('u1');
select t.ok((public.complete_assignment(t.id('kitchenA')) ->> 'status') = 'completed', 'u1 completes kitchen');
select t.ok(t.n($q$select count(*) from public.chore_completions where user_id = t.id('u1') and effort_awarded = 4$q$) = 1,
  'completion logged with the chore''s effort snapshot');
select t.ok(t.n($q$select count(*) from public.chore_assignments a join public.chores c on c.id = a.chore_id
  where c.default_kind = 'kitchen' and a.status = 'pending' and a.assigned_to = t.id('u2')$q$) = 1,
  'next kitchen turn opened for u2 (u1 cooling down, u3 has en-suite kitchen)');
select t.ok((public.complete_assignment(t.id('kitchenA')) ->> 'status') = 'already_completed', 'replayed request is idempotent');
select t.ok(t.n($q$select count(*) from public.chore_completions where assignment_id = t.id('kitchenA')$q$) = 1, 'replay did not double-credit');
-- Cooldown, with the next turn forced due today so the not-due check can't be
-- what refuses it. Rolled back so later checks see the same data.
begin;
reset role;
insert into t.ids select 'nextKitchenA', a.id from public.chore_assignments a
  join public.chores c on c.id = a.chore_id
  where a.household_id = t.id('houseA') and c.default_kind = 'kitchen' and a.status = 'pending';
update public.chore_assignments set due_date = current_date where id = t.id('nextKitchenA');
select t.as_user('u1');
select t.ok(t.sqlstate($q$select public.complete_assignment(t.id('nextKitchenA'))$q$) = 'CW403',
  'cooldown blocks u1 from taking u2''s kitchen turn');
reset role;
-- What the picker does when u1 is the only eligible person.
update public.chore_assignments set assigned_to = t.id('u1') where id = t.id('nextKitchenA');
select t.as_user('u1');
select t.ok(t.sqlstate($q$select public.complete_assignment(t.id('nextKitchenA'))$q$) = 'ok',
  'cooldown never blocks your own turn');
rollback;
select t.as_user('u2');
select t.ok(t.sqlstate($q$select public.complete_assignment((select a.id from public.chore_assignments a
  join public.chores c on c.id = a.chore_id where c.default_kind = 'kitchen' and a.status = 'pending'))$q$) = 'CW403',
  'a turn that is not due yet cannot be completed, even by its assignee');
select t.as_user('u2');
select t.ok(t.sqlstate($q$select public.complete_assignment(t.id('kitchenA'))$q$) = 'CW409', 'someone else completing a done assignment -> CW409');
reset role;

-- ── owners ───────────────────────────────────────────────────────────────
select t.as_user('ownerA');
select t.ok(t.affected($q$update public.households set name = 'House A!' where id = t.id('houseA')$q$) = 1, 'owner can rename own house');
select t.ok(t.affected($q$delete from public.bathrooms where id = t.id('bathA2')$q$) = 1, 'owner can delete an own bathroom');
select t.ok(t.n('select count(*) from public.profiles where household_id is not null') = 3, 'owner sees own tenants');
select t.ok(t.n('select count(*) from public.chore_completions') >= 1, 'owner has read-only oversight of the ledger');
select t.ok(t.fails($q$insert into public.chore_completions (household_id, assignment_id, chore_id, user_id, effort_awarded)
  select household_id, id, chore_id, assigned_to, 1 from public.chore_assignments limit 1$q$), 'owner cannot write the ledger');
select t.as_user('ownerB');
select t.ok(t.affected($q$update public.households set name = 'pwned' where id = t.id('houseA')$q$) = 0, 'other owner cannot rename A');
select t.ok(t.affected($q$delete from public.households where id = t.id('houseA')$q$) = 0, 'other owner cannot delete A');
reset role;

-- ── schema-level integrity (superuser, bypasses RLS on purpose) ──────────
select t.ok(t.fails($q$insert into public.chore_assignments (household_id, chore_id, assigned_to, due_date)
  select t.id('houseB'), id, t.id('v1'), current_date from public.chores
  where household_id = t.id('houseA') and default_kind = 'kitchen'$q$), 'composite FK: assignment cannot point at another house''s chore');
select t.ok(t.sqlstate($q$insert into public.chore_assignments (household_id, chore_id, assigned_to, due_date)
  select household_id, id, t.id('u1'), current_date from public.chores
  where household_id = t.id('houseA') and default_kind = 'kitchen'$q$) = '23505', 'one pending assignment per chore');
select t.ok(t.sqlstate($q$insert into public.chore_completions (household_id, assignment_id, chore_id, user_id, effort_awarded)
  select household_id, id, chore_id, t.id('u2'), 1 from public.chore_assignments where id = t.id('kitchenA')$q$) = '23505',
  'one completion per assignment');
select t.ok(t.sqlstate($q$insert into public.chores (household_id, name, effort_weight, frequency_days, default_kind)
  values (t.id('houseA'), 'Kitchen 2', 4, 7, 'kitchen')$q$) = '23505', 'one default chore per (house, kind, bathroom)');

-- Two foreign keys between the same two tables make PostgREST embeds ambiguous,
-- which broke the chore list once (0007 -> 0010). SQL tests can't see that, so
-- check the shape directly. chore_swaps is exempt: from_user/to_user, never embedded.
select t.ok(not exists (
  select 1 from pg_constraint
  where contype = 'f' and connamespace = 'public'::regnamespace and conrelid <> 'public.chore_swaps'::regclass
  group by conrelid, confrelid having count(*) > 1
), 'no duplicate foreign keys between two tables');

-- ── 0012: chores, emails, scores ─────────────────────────────────────────
select t.as_user('u1');
select t.ok(t.fails($q$update public.chores set effort_weight = 5, frequency_days = 1$q$), 'tenant cannot edit chores');
select t.ok(t.fails('select email from public.profiles'), 'housemates cannot read email addresses');
select t.ok(t.n($q$select count(*) from public.member_scores where household_id <> t.id('houseA')$q$) = 0, 'scores view obeys RLS');
select t.ok(t.n($q$select score from public.member_scores where user_id = t.id('u1')$q$) = 4, 'scores view sums the ledger');

-- ── 0012: offboarding ────────────────────────────────────────────────────
select t.ok(t.sqlstate($q$select public.remove_member(t.id('u2'))$q$) = 'CW403', 'tenant cannot remove a housemate');
select t.as_user('ownerB');
select t.ok(t.sqlstate($q$select public.remove_member(t.id('u2'))$q$) = 'CW403', 'another owner cannot remove the tenant');
select t.as_user('ownerA');
select t.ok(t.sqlstate($q$select public.remove_member(t.id('u1'))$q$) = 'ok', 'owner can remove a tenant');
reset role;
select t.ok(t.n($q$select count(*) from public.profiles where id = t.id('u1') and household_id is null and room_number is null$q$) = 1,
  'removed tenant is out and the room is free');
select t.ok(t.n($q$select count(*) from public.chore_assignments where status = 'pending' and assigned_to = t.id('u1')$q$) = 0,
  'removed tenant holds no open turns');
select t.ok(t.n($q$select count(*) from public.chore_assignments where status = 'pending' and household_id = t.id('houseA')$q$) = 3,
  'every chore was handed to someone still there');
select t.ok(t.n($q$select count(*) from public.chore_completions where user_id = t.id('u1')$q$) = 1, 'history survives removal');
select t.as_user('u1');
select t.ok(t.n('select count(*) from public.chores') = 0, 'removed tenant can no longer read the house');
select t.ok(t.sqlstate($q$select public.join_household('AAAAAA','U One',1,t.id('bathA1'))$q$) = 'CW404', 'old invite code stops working');
select t.as_user('u2');
select t.ok(t.sqlstate($q$select public.remove_member(t.id('u2'))$q$) = 'ok', 'tenant can leave on their own');
reset role;

-- ── 0012: history cannot be cascaded away by removing a bathroom ─────────
insert into public.bathrooms (household_id, label) values (t.id('houseA'), 'Spare');
insert into public.chores (household_id, name, effort_weight, frequency_days, default_kind, bathroom_id)
select household_id, 'Spare cleaning', 3, 7, 'bathroom', id from public.bathrooms where label = 'Spare';
-- (both bathroom users have left by now, so make the completed turn directly)
with a as (
  insert into public.chore_assignments (household_id, chore_id, assigned_to, due_date, status)
  select household_id, id, t.id('u3'), current_date, 'done' from public.chores where bathroom_id = t.id('bathA1')
  returning id, household_id, chore_id
)
insert into public.chore_completions (household_id, assignment_id, chore_id, user_id, effort_awarded)
select household_id, id, chore_id, t.id('u3'), 3 from a;

select t.as_user('ownerA');
select t.ok(t.affected($q$delete from public.bathrooms where label = 'Spare'$q$) = 1, 'bathroom with no history can be removed');
select t.ok(t.sqlstate($q$delete from public.bathrooms where id = t.id('bathA1')$q$) = '23503', 'bathroom with history cannot be removed');
select t.ok(t.affected($q$delete from public.households where id = t.id('houseA')$q$) = 1, 'deleting a whole house still works');
reset role;

-- ── 0014: tied points -> fewest open turns ───────────────────────────────
-- Three newcomers, all on 0. d1 joins first and holds every turn.
insert into t.ids select n, gen_random_uuid() from unnest(array['d1','d2','d3','houseD','bathD']) n;
insert into auth.users (id, email) select id, name || '@test.dev' from t.ids where name in ('d1','d2','d3');
insert into public.households (id, name, invite_code, owner_id, room_count)
  values (t.id('houseD'), 'House D', 'DDDDDD', t.id('ownerC'), 3);
insert into public.bathrooms (id, household_id, label) values (t.id('bathD'), t.id('houseD'), 'Bathroom 1');
insert into public.rooms (household_id, room_number) select t.id('houseD'), generate_series(1, 3);

select t.as_user('d1'); select public.join_household('DDDDDD', 'D One', 1, t.id('bathD'));
select t.as_user('d2'); select public.join_household('DDDDDD', 'D Two', 2, t.id('bathD'));
select t.as_user('d3'); select public.join_household('DDDDDD', 'D Three', 3, t.id('bathD'));

select t.as_user('d1');
select public.complete_assignment(a.id) from public.chore_assignments a
  join public.chores c on c.id = a.chore_id where c.default_kind = 'kitchen' and a.status = 'pending';
select public.complete_assignment(a.id) from public.chore_assignments a
  join public.chores c on c.id = a.chore_id where c.default_kind = 'common_area' and a.status = 'pending';
select t.ok(t.n($q$select count(distinct assigned_to) from public.chore_assignments
  where status = 'pending' and assigned_to in (t.id('d2'), t.id('d3'))$q$) = 2,
  'tied on points: the next turn goes to whoever holds fewer open turns');
reset role;

-- Points outrank open turns. d1: 6 points, nothing open. d2: just did the
-- bathroom. d3: 0 points but already holding a turn, and must still get it.
select t.as_user('d2');
select public.complete_assignment(a.id) from public.chore_assignments a
  join public.chores c on c.id = a.chore_id where c.default_kind = 'bathroom' and a.status = 'pending';
select t.ok(t.n($q$select count(*) from public.chore_assignments a join public.chores c on c.id = a.chore_id
  where c.default_kind = 'bathroom' and a.status = 'pending' and a.assigned_to = t.id('d3')$q$) = 1,
  'fewest points goes next, even when already holding a turn');
reset role;
