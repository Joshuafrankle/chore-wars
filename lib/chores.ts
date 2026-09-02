import type { SupabaseClient } from "@supabase/supabase-js";
import { assignNextTurn } from "./fairness";

type ChoreKind = "kitchen" | "common_area" | "bathroom";

// Opens the next turn for a chore, using the household's *overall* fairness
// scores (every completion across every chore) — not just this chore's own
// history — so someone who's carrying a different heavy chore doesn't also
// get picked here. `bathroomId` restricts who's eligible (a bathroom chore
// only draws from people who picked that bathroom); leave it null for
// whole-household chores like kitchen/common area. For kitchen chores
// specifically, anyone whose room has its own en-suite kitchen is skipped
// too — they've got nothing to do with the shared one.
//
// Also skips anyone who completed *this specific chore* within its own
// cadence (a weekly chore's last doer isn't reassigned it for a week) —
// otherwise the lowest-scorer could keep getting handed the same chore
// back-to-back. If that exclusion would leave nobody eligible (a small
// bathroom group where everyone's done it recently), it's dropped rather
// than leaving no one to assign. This is a UX nicety, not the actual
// guard — the real enforcement is in the complete route, which refuses to
// credit a completion from someone who did this chore too recently
// regardless of who it's currently assigned to.
export async function createNextAssignment(
  supabase: SupabaseClient,
  householdId: string,
  choreId: string,
  frequencyDays: number,
  bathroomId: string | null = null,
  defaultKind: ChoreKind = "bathroom",
) {
  const membersQuery = supabase
    .from("profiles")
    .select("id, room_number")
    .eq("household_id", householdId);

  const cooldownStart = new Date();
  cooldownStart.setDate(cooldownStart.getDate() - frequencyDays);

  const [{ data: members }, { data: completions }, { data: recentOwnCompletions }, { data: rooms }] =
    await Promise.all([
      bathroomId ? membersQuery.eq("bathroom_id", bathroomId) : membersQuery,
      supabase
        .from("chore_completions")
        .select("user_id, effort_awarded")
        .eq("household_id", householdId),
      supabase
        .from("chore_completions")
        .select("user_id")
        .eq("chore_id", choreId)
        .gte("completed_at", cooldownStart.toISOString()),
      defaultKind === "kitchen"
        ? supabase
            .from("rooms")
            .select("room_number, has_ensuite_kitchen")
            .eq("household_id", householdId)
            .eq("has_ensuite_kitchen", true)
        : Promise.resolve({ data: null }),
    ]);

  const ensuiteKitchenRoomNumbers = new Set((rooms ?? []).map((room) => room.room_number as number));

  const memberIds = (members ?? [])
    .filter((member) => !ensuiteKitchenRoomNumbers.has(member.room_number as number))
    .map((member) => member.id as string);

  const recentCompleterIds = [
    ...new Set((recentOwnCompletions ?? []).map((completion) => completion.user_id as string)),
  ];
  const eligibleAfterCooldown = memberIds.filter((id) => !recentCompleterIds.includes(id));

  const assignee = assignNextTurn(
    (completions ?? []).map((completion) => ({
      userId: completion.user_id as string,
      effortAwarded: completion.effort_awarded as number,
    })),
    eligibleAfterCooldown.length > 0 ? eligibleAfterCooldown : memberIds,
  );

  const dueDate = new Date();
  dueDate.setDate(dueDate.getDate() + frequencyDays);

  return supabase.from("chore_assignments").insert({
    household_id: householdId,
    chore_id: choreId,
    assigned_to: assignee,
    due_date: dueDate.toISOString().slice(0, 10),
  });
}

const CHORE_FREQUENCY_DAYS = 7;

async function ensureChore(
  supabase: SupabaseClient,
  householdId: string,
  defaultKind: ChoreKind,
  name: string,
  effortWeight: number,
  bathroomId: string | null,
) {
  const existingQuery = supabase
    .from("chores")
    .select("id")
    .eq("household_id", householdId)
    .eq("default_kind", defaultKind);

  const { data: existing } = await (bathroomId
    ? existingQuery.eq("bathroom_id", bathroomId)
    : existingQuery.is("bathroom_id", null)
  ).maybeSingle();
  if (existing) return;

  const { data: chore, error } = await supabase
    .from("chores")
    .insert({
      household_id: householdId,
      name,
      effort_weight: effortWeight,
      frequency_days: CHORE_FREQUENCY_DAYS,
      default_kind: defaultKind,
      bathroom_id: bathroomId,
    })
    .select("id")
    .single();
  if (error || !chore) return;

  try {
    await createNextAssignment(
      supabase,
      householdId,
      chore.id,
      CHORE_FREQUENCY_DAYS,
      bathroomId,
      defaultKind,
    );
  } catch {
    // No eligible member yet (shouldn't happen — this only runs right
    // after a tenant joins) — leave the chore assignment-less rather than
    // fail the join that triggered this.
  }
}

// The household's standing duties: kitchen and common area are always
// whole-household (minus en-suite-kitchen rooms for kitchen); a bathroom
// chore is created per distinct bathroom, the first time someone picks
// it. Called whenever a tenant joins — bathroomId/bathroomLabel are null
// for a tenant whose room has its own en-suite bathroom, so no shared
// bathroom chore gets created on their account.
export async function ensureDefaultChores(
  supabase: SupabaseClient,
  householdId: string,
  bathroomId: string | null,
  bathroomLabel: string | null,
) {
  const tasks = [
    ensureChore(supabase, householdId, "kitchen", "Kitchen cleaning", 4, null),
    ensureChore(supabase, householdId, "common_area", "Common area cleaning", 2, null),
  ];
  if (bathroomId && bathroomLabel) {
    tasks.push(ensureChore(supabase, householdId, "bathroom", `${bathroomLabel} cleaning`, 3, bathroomId));
  }
  await Promise.all(tasks);
}
