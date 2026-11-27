import Link from "next/link";
import { notFound } from "next/navigation";
import { requireHouseholdMember } from "@/lib/auth";
import { computeStreak } from "@/lib/streaks";
import { AVATAR_OPACITIES, initials } from "@/lib/avatar";
import { RemoveMemberButton } from "../../remove-member-button";

type MemberProfile = {
  id: string;
  display_name: string;
  room_number: number | null;
  bathroom: { label: string } | null;
};

type CompletionRow = {
  id: string;
  completed_at: string;
  effort_awarded: number;
  chores: { name: string } | null;
  chore_assignments: { due_date: string } | null;
};

export default async function MemberProfilePage({
  params,
}: {
  params: Promise<{ id: string }>;
}) {
  const { id } = await params;
  const { supabase, user, householdId } = await requireHouseholdMember();

  const [{ data: member }, { data: completions }, { data: scoreRow }, { data: members }] =
    await Promise.all([
      // Scoped to the caller's own household — a stranger's profile id
      // just returns nothing under RLS, not another household's data.
      supabase
        .from("profiles")
        .select("id, display_name, room_number, bathroom:bathrooms(label)")
        .eq("id", id)
        .eq("household_id", householdId)
        .maybeSingle<MemberProfile>(),
      // Also used for the streak below — capped at 20, so an active streak
      // longer than that would be undercounted (acceptable for now; the
      // history list needs a cap regardless).
      supabase
        .from("chore_completions")
        .select("id, completed_at, effort_awarded, chores(name), chore_assignments(due_date)")
        .eq("household_id", householdId)
        .eq("user_id", id)
        .order("completed_at", { ascending: false })
        .limit(20)
        .returns<CompletionRow[]>(),
      supabase
        .from("member_scores")
        .select("score")
        .eq("household_id", householdId)
        .eq("user_id", id)
        .maybeSingle(),
      supabase.from("profiles").select("id").eq("household_id", householdId),
    ]);

  if (!member) notFound();

  const score = (scoreRow?.score as number | undefined) ?? 0;
  const avatarIndex = (members ?? []).findIndex((m) => m.id === member.id);
  const streak = computeStreak(
    (completions ?? [])
      .filter((completion) => completion.chore_assignments)
      .map((completion) => ({
        completedAt: completion.completed_at,
        dueDate: completion.chore_assignments!.due_date,
      })),
  );

  return (
    <main className="flex flex-1 flex-col gap-6 bg-hallway px-6 py-10">
      <Link href="/" className="text-sm text-ink/60 hover:text-ink">
        ← Back
      </Link>

      <div className="flex items-center gap-4">
        <span
          className="flex h-14 w-14 shrink-0 items-center justify-center rounded-full bg-coral font-display text-lg font-semibold text-doorframe"
          style={{
            opacity: AVATAR_OPACITIES[Math.max(avatarIndex, 0) % AVATAR_OPACITIES.length],
          }}
          aria-hidden="true"
        >
          {initials(member.display_name)}
        </span>
        <div className="min-w-0">
          <h1 className="truncate font-display text-2xl font-semibold tracking-tight text-ink">
            {member.display_name}
          </h1>
          <p className="truncate text-sm text-ink/60">
            {member.room_number ? `Room ${member.room_number}` : "No room set"} ·{" "}
            {member.bathroom?.label ?? "No bathroom set"}
          </p>
        </div>
      </div>

      <div className="flex gap-3">
        <div className="card-elevated flex-1 rounded-3xl bg-doorframe p-5">
          <p className="text-sm text-ink/60">Fairness score</p>
          <p className="font-display text-3xl font-semibold text-coral">{score}</p>
        </div>
        <div className="card-elevated flex-1 rounded-3xl bg-doorframe p-5">
          <p className="text-sm text-ink/60">On-time streak</p>
          <p className="font-display text-3xl font-semibold text-spruce">
            {streak}
            {streak > 0 && " 🔥"}
          </p>
        </div>
      </div>

      <div>
        <h2 className="mb-3 font-display text-lg font-semibold text-ink">Recent completions</h2>
        {!completions?.length ? (
          <p className="card-elevated rounded-3xl bg-doorframe p-6 text-center text-ink/70">
            No chores completed yet.
          </p>
        ) : (
          <ul className="flex flex-col gap-2">
            {completions.map((completion) => (
              <li
                key={completion.id}
                className="flex items-center justify-between rounded-xl bg-doorframe p-3"
              >
                <span className="text-ink">{completion.chores?.name ?? "Chore"}</span>
                <span className="text-sm text-ink/60">
                  +{completion.effort_awarded} ·{" "}
                  {new Date(completion.completed_at).toLocaleDateString("en-GB", {
                    day: "numeric",
                    month: "short",
                  })}
                </span>
              </li>
            ))}
          </ul>
        )}
      </div>

      {member.id === user.id && (
        <div className="flex justify-center">
          <RemoveMemberButton
            userId={user.id}
            label="Leave house"
            title="Leave this house?"
            description="You lose access straight away and your turns pass to others. You'd need the new invite code to come back."
          />
        </div>
      )}
    </main>
  );
}
