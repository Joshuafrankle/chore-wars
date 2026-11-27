"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import type { ChoresData } from "@/lib/chores-data";
import { isDoable } from "@/lib/chore-status";
import { ChoreCard } from "./chore-card";
import { DueBadge } from "./due-badge";
import { Leaderboard } from "./leaderboard";

async function fetchChores(): Promise<ChoresData> {
  const res = await fetch("/api/chores", { cache: "no-store" });
  if (!res.ok) throw new Error("Couldn't load chores.");
  return res.json();
}

async function completeAssignment(assignmentId: string) {
  const res = await fetch(`/api/chores/${assignmentId}/complete`, { method: "POST" });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(body.error ?? "Couldn't mark that done.");
  return body;
}

export function ChoresList({
  initialData,
  currentUserId,
}: {
  initialData: ChoresData;
  currentUserId: string;
}) {
  const queryClient = useQueryClient();
  const [animatingId, setAnimatingId] = useState<string | null>(null);
  // Completed and already shown under "Coming up", possibly before the server has answered.
  const [movedId, setMovedId] = useState<string | null>(null);
  // Keyed by chore, not assignment: after a 409 the refetch brings a new
  // assignment id, which used to make the message vanish.
  const [error, setError] = useState<{ choreId?: string; message: string } | null>(null);
  // Per user, so a second account in the same tab never sees cached data.
  const queryKey = ["chores", currentUserId];

  // staleTime: initialData counts as fetched "now", so the default 0 would
  // refetch immediately on mount and throw the server render away.
  const { data } = useQuery({
    queryKey,
    queryFn: fetchChores,
    initialData,
    staleTime: 15_000,
  });

  const mutation = useMutation({
    mutationFn: completeAssignment,
    onMutate: async (assignmentId: string) => {
      setError(null);
      setAnimatingId(assignmentId);
      // Optimistic move: when the animation ends the card leaves "To do",
      // without waiting for the server. onError undoes it.
      let timer: ReturnType<typeof setTimeout> | undefined;
      const animation = new Promise<void>((resolve) => {
        timer = setTimeout(() => {
          setAnimatingId(null);
          setMovedId(assignmentId);
          resolve();
        }, 650);
      });
      await queryClient.cancelQueries({ queryKey });

      const previous = queryClient.getQueryData<ChoresData>(queryKey);
      const chore = previous?.chores.find((c) => c.assignment?.id === assignmentId);
      if (previous && chore) {
        queryClient.setQueryData<ChoresData>(queryKey, {
          ...previous,
          members: previous.members.map((member) =>
            member.id === currentUserId
              ? { ...member, score: member.score + chore.effortWeight }
              : member,
          ),
        });
      }
      return { previous, animation, timer, choreId: chore?.id };
    },
    onError: (err, _assignmentId, context) => {
      if (context?.previous) queryClient.setQueryData(queryKey, context.previous);
      clearTimeout(context?.timer);
      setMovedId(null);
      // No point playing the success animation for a rejected completion.
      setAnimatingId(null);
      setError({
        choreId: context?.choreId,
        message: err instanceof Error ? err.message : "Something went wrong.",
      });
      // A 403/409 means our view was stale — resync now, there's no animation to protect.
      queryClient.invalidateQueries({ queryKey });
    },
    onSuccess: async (_data, _assignmentId, context) => {
      // Don't swap in the server's data mid-animation: the new assignment id
      // would cut it short. Awaiting both keeps the buttons disabled until the
      // list is fresh.
      await context.animation;
      await queryClient.invalidateQueries({ queryKey });
    },
  });

  // Unassigned chores stay in "To do" so they're never hidden.
  const isLater = (c: ChoresData["chores"][number]) =>
    !!c.assignment && (c.assignment.id === movedId || !isDoable(c.assignment.dueDate));
  const todo = data.chores.filter((c) => !isLater(c));
  const later = data.chores.filter(isLater);

  return (
    <div className="flex flex-col gap-6">
      <Leaderboard members={data.members} />

      <div>
        <h2 className="mb-3 font-display text-lg font-semibold text-ink">To do</h2>
        {!data.chores.length ? (
          <p className="card-elevated rounded-3xl bg-doorframe p-6 text-center text-ink/70">
            Nothing set up yet — kitchen, bathroom, and common area duty appear here as soon as
            your household has members.
          </p>
        ) : !todo.length ? (
          <p className="card-elevated rounded-3xl bg-doorframe p-6 text-center text-ink/70">
            All caught up. Nothing is due right now.
          </p>
        ) : (
          <ul className="flex flex-col gap-3">
            {todo.map((chore, index) => (
              <ChoreCard
                key={chore.id}
                chore={chore}
                index={index}
                isAnimating={animatingId === chore.assignment?.id}
                disabled={mutation.isPending}
                errorMessage={error?.choreId === chore.id ? error.message : undefined}
                onComplete={() => chore.assignment && mutation.mutate(chore.assignment.id)}
              />
            ))}
          </ul>
        )}
      </div>

      {later.length > 0 && (
        <div>
          <h2 className="mb-3 font-display text-lg font-semibold text-ink">Coming up</h2>
          <ul className="flex flex-col gap-2">
            {later.map((chore) => (
              <li key={chore.id} className="rounded-2xl bg-doorframe px-4 py-3 text-sm">
                <span className="font-medium text-ink">{chore.name}</span>
                <p className="text-ink/60">
                  {chore.assignment!.id === movedId ? (
                    // Only the database decides who's next, so don't guess.
                    "Done · picking who's next…"
                  ) : (
                    <>
                      {chore.assignment!.assigneeName}&apos;s turn ·{" "}
                      <DueBadge dueDate={chore.assignment!.dueDate} />
                    </>
                  )}
                </p>
              </li>
            ))}
          </ul>
        </div>
      )}
    </div>
  );
}
