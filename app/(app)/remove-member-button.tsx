"use client";

import { useActionState } from "react";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogDescription,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { removeMember, type ActionState } from "./member-actions";

const initialState: ActionState = {};

export function RemoveMemberButton({
  userId,
  label,
  title,
  description,
}: {
  userId: string;
  label: string;
  title: string;
  description: string;
}) {
  const [state, formAction, pending] = useActionState(removeMember, initialState);

  return (
    <Dialog>
      <DialogTrigger className="shrink-0 rounded-xl border border-overdue/30 px-3 py-2 text-sm font-medium text-overdue transition-colors hover:bg-overdue/10 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-overdue">
        {label}
      </DialogTrigger>
      <DialogContent>
        <DialogTitle>{title}</DialogTitle>
        <DialogDescription>{description}</DialogDescription>

        {state.error && <p className="mt-2 text-sm text-overdue">{state.error}</p>}

        <div className="mt-4 flex gap-2">
          <DialogClose className="flex-1 rounded-xl border border-ink/15 px-4 py-2 text-sm font-medium text-ink transition-colors hover:bg-hallway focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-coral">
            Cancel
          </DialogClose>
          <form action={formAction} className="flex-1">
            <input type="hidden" name="userId" value={userId} />
            <button
              type="submit"
              disabled={pending}
              className="w-full rounded-xl bg-overdue px-4 py-2 text-sm font-medium text-doorframe transition-colors hover:bg-overdue/90 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-overdue focus-visible:ring-offset-2 focus-visible:ring-offset-doorframe disabled:opacity-60"
            >
              {pending ? "Working…" : label}
            </button>
          </form>
        </div>
      </DialogContent>
    </Dialog>
  );
}
