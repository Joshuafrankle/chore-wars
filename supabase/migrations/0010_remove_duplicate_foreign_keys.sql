-- Fixes the empty chore list introduced by 0007.
--
-- 0007 added composite (id, household_id) foreign keys NEXT TO the original
-- single-column ones. Two foreign keys between the same pair of tables make
-- PostgREST embeds ambiguous (PGRST201), so `chores -> chore_assignments` and
-- `chore_completions -> chore_assignments` queries failed.
--
-- The composite keys enforce everything the old ones did (both columns are NOT
-- NULL, same ON DELETE CASCADE), so the old ones are simply redundant.

alter table public.chore_assignments drop constraint chore_assignments_chore_id_fkey;
alter table public.chore_completions drop constraint chore_completions_assignment_id_fkey;

-- Make the API re-read the relationships now.
notify pgrst, 'reload schema';
