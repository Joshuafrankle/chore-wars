import Link from "next/link";
import { requireHouseholdOwner } from "@/lib/auth";
import { computeStreak } from "@/lib/streaks";
import { initials } from "@/lib/avatar";
import { EditHouseForm } from "./edit-house-form";
import { DeleteHouseButton } from "./delete-house-button";
import { BathroomsManager } from "./bathrooms-manager";
import { RoomsManager } from "./rooms-manager";
import { RemoveMemberButton } from "../../remove-member-button";

type TenantRow = {
  id: string;
  display_name: string;
  room_number: number | null;
  bathroom_id: string | null;
  bathroom: { label: string } | null;
};

export default async function HouseDetailPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const { supabase, household } = await requireHouseholdOwner(id);

  const [{ data: tenants }, { data: completions }, { data: bathrooms }, { data: rooms }, { data: scoreRows }] =
    await Promise.all([
      supabase
        .from("profiles")
        .select("id, display_name, room_number, bathroom_id, bathroom:bathrooms(label)")
        .eq("household_id", household.id)
        .order("room_number")
        .returns<TenantRow[]>(),
      supabase
        .from("chore_completions")
        .select("user_id, effort_awarded, completed_at, chore_assignments(due_date)")
        .eq("household_id", household.id)
        .order("completed_at", { ascending: false })
        .limit(500) // streaks only; totals come from member_scores
        .returns<
          { user_id: string; effort_awarded: number; completed_at: string; chore_assignments: { due_date: string } | null }[]
        >(),
      supabase.from("bathrooms").select("id, label").eq("household_id", household.id).order("label"),
      supabase
        .from("rooms")
        .select("id, room_number, has_ensuite_bathroom, has_ensuite_kitchen")
        .eq("household_id", household.id)
        .order("room_number"),
      supabase.from("member_scores").select("user_id, score, completions").eq("household_id", household.id),
    ]);

  // Totals include people who have since left: their completions stay on record.
  const scores = new Map((scoreRows ?? []).map((row) => [row.user_id as string, row.score as number]));
  const totalPoints = (scoreRows ?? []).reduce((sum, row) => sum + (row.score as number), 0);
  const totalCompletions = (scoreRows ?? []).reduce((sum, row) => sum + (row.completions as number), 0);
  const bathroomsWithCounts = (bathrooms ?? []).map((bathroom) => ({
    ...bathroom,
    occupantCount: (tenants ?? []).filter((t) => t.bathroom_id === bathroom.id).length,
  }));
  const roomsWithOccupants = (rooms ?? []).map((room) => ({
    ...room,
    occupantName:
      (tenants ?? []).find((t) => t.room_number === room.room_number)?.display_name ?? null,
  }));

  return (
    <main className="flex flex-1 flex-col gap-6 bg-hallway px-6 py-10">
      <Link href="/" className="text-sm text-ink/60 hover:text-ink">
        ← Back
      </Link>

      <div>
        <h1 className="font-display text-2xl font-semibold tracking-tight text-ink">
          {household.name}
        </h1>
        <p className="mt-0.5 text-sm text-ink/60">
          Invite code <span className="font-medium tracking-widest text-coral">{household.invite_code}</span>
        </p>
      </div>

      <div className="flex gap-3">
        <div className="card-elevated flex-1 rounded-3xl bg-doorframe p-5">
          <p className="text-sm text-ink/60">Tenants</p>
          <p className="font-display text-3xl font-semibold text-ink">
            {tenants?.length ?? 0}/{household.room_count}
          </p>
        </div>
        <div className="card-elevated flex-1 rounded-3xl bg-doorframe p-5">
          <p className="text-sm text-ink/60">Chores done</p>
          <p className="font-display text-3xl font-semibold text-coral">{totalCompletions}</p>
        </div>
        <div className="card-elevated flex-1 rounded-3xl bg-doorframe p-5">
          <p className="text-sm text-ink/60">Points earned</p>
          <p className="font-display text-3xl font-semibold text-spruce">{totalPoints}</p>
        </div>
      </div>

      <div>
        <h2 className="mb-3 font-display text-lg font-semibold text-ink">Tenants</h2>
        {!tenants?.length ? (
          <p className="card-elevated rounded-2xl bg-doorframe p-6 text-center text-ink/70">
            No tenants yet — share the invite code above.
          </p>
        ) : (
          <ul className="flex flex-col gap-2">
            {tenants.map((tenant) => {
              const streak = computeStreak(
                (completions ?? [])
                  .filter((c) => c.user_id === tenant.id && c.chore_assignments)
                  .map((c) => ({ completedAt: c.completed_at, dueDate: c.chore_assignments!.due_date })),
              );
              return (
                <li
                  key={tenant.id}
                  className="card-elevated flex items-center gap-3 rounded-xl bg-doorframe p-3"
                >
                  <span
                    className="flex h-9 w-9 shrink-0 items-center justify-center rounded-full bg-coral font-display text-xs font-semibold text-doorframe"
                    aria-hidden="true"
                  >
                    {initials(tenant.display_name)}
                  </span>
                  <div className="min-w-0 flex-1">
                    <p className="truncate font-medium text-ink">{tenant.display_name}</p>
                    <p className="truncate text-sm text-ink/60">
                      {tenant.room_number ? `Room ${tenant.room_number}` : "No room"} ·{" "}
                      {tenant.bathroom?.label ?? "No bathroom"} · {streak} day streak
                    </p>
                  </div>
                  <span className="shrink-0 text-sm font-medium text-ink">
                    {scores.get(tenant.id) ?? 0} pts
                  </span>
                  <RemoveMemberButton
                    userId={tenant.id}
                    label="Remove"
                    title={`Remove ${tenant.display_name}?`}
                    description="They lose access to this house straight away, their turns pass to others, and the invite code changes. Their past completions stay on record."
                  />
                </li>
              );
            })}
          </ul>
        )}
      </div>

      <div>
        <h2 className="mb-3 font-display text-lg font-semibold text-ink">House settings</h2>
        <div className="card-elevated rounded-3xl bg-doorframe p-5">
          <EditHouseForm household={household} />
        </div>
      </div>

      <div>
        <h2 className="mb-3 font-display text-lg font-semibold text-ink">Bathrooms</h2>
        <p className="-mt-2 mb-3 text-sm text-ink/60">Changes here save instantly.</p>
        <div className="card-elevated rounded-3xl bg-doorframe p-5">
          <BathroomsManager householdId={household.id} bathrooms={bathroomsWithCounts} />
        </div>
      </div>

      <div>
        <h2 className="mb-3 font-display text-lg font-semibold text-ink">Rooms</h2>
        <p className="-mt-2 mb-3 text-sm text-ink/60">
          Mark a room as en-suite and its tenant skips that shared chore entirely.
          Changes here save instantly.
        </p>
        <div className="card-elevated rounded-3xl bg-doorframe p-5">
          <RoomsManager householdId={household.id} rooms={roomsWithOccupants} />
        </div>
      </div>

      <DeleteHouseButton householdId={household.id} tenantCount={tenants?.length ?? 0} />
    </main>
  );
}
