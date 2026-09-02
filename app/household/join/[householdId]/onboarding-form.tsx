"use client";

import { useActionState, useState } from "react";
import { joinHousehold, type ActionState } from "../../actions";

const initialState: ActionState = {};

type Bathroom = { id: string; label: string };
type RoomOption = { roomNumber: number; hasEnsuiteBathroom: boolean; hasEnsuiteKitchen: boolean };

const fieldClass =
  "rounded-xl border border-ink/15 bg-doorframe px-4 py-3 text-ink outline-none placeholder:text-ink/40 focus-visible:ring-2 focus-visible:ring-coral";

export function OnboardingForm({
  householdId,
  defaultName,
  bathrooms,
  availableRooms,
}: {
  householdId: string;
  defaultName: string;
  bathrooms: Bathroom[];
  availableRooms: RoomOption[];
}) {
  const [state, formAction, pending] = useActionState(joinHousehold, initialState);
  const [selectedRoom, setSelectedRoom] = useState<RoomOption | null>(null);
  const needsSharedBathroom = !selectedRoom?.hasEnsuiteBathroom;

  return (
    <form action={formAction} className="flex w-full flex-col gap-3">
      <input type="hidden" name="householdId" value={householdId} />

      <label htmlFor="displayName" className="text-sm font-medium text-ink">
        Your name
      </label>
      <input
        id="displayName"
        name="displayName"
        required
        maxLength={40}
        defaultValue={defaultName.slice(0, 40)}
        placeholder="e.g. Priya"
        className={fieldClass}
      />

      <label htmlFor="roomNumber" className="text-sm font-medium text-ink">
        Your room
      </label>
      <select
        id="roomNumber"
        name="roomNumber"
        required
        defaultValue=""
        className={fieldClass}
        onChange={(event) => {
          const room = availableRooms.find((r) => r.roomNumber === Number(event.target.value));
          setSelectedRoom(room ?? null);
        }}
      >
        <option value="" disabled>
          Choose a room
        </option>
        {availableRooms.map((room) => (
          <option key={room.roomNumber} value={room.roomNumber}>
            Room {room.roomNumber}
            {room.hasEnsuiteBathroom && room.hasEnsuiteKitchen
              ? " (en-suite bathroom + kitchen)"
              : room.hasEnsuiteBathroom
                ? " (en-suite bathroom)"
                : room.hasEnsuiteKitchen
                  ? " (en-suite kitchen)"
                  : ""}
          </option>
        ))}
      </select>

      {selectedRoom?.hasEnsuiteKitchen && (
        <p className="-mt-1 text-sm text-ink/60">
          This room has its own kitchen, so you won&apos;t be on kitchen duty.
        </p>
      )}

      {needsSharedBathroom ? (
        <fieldset className="flex flex-col gap-2">
          <legend className="mb-1 text-sm font-medium text-ink">Which bathroom do you use?</legend>
          {bathrooms.map((bathroom, index) => (
            <label
              key={bathroom.id}
              className="flex items-center gap-3 rounded-xl border border-ink/15 bg-doorframe px-4 py-3 text-ink has-[:checked]:border-coral"
            >
              <input
                type="radio"
                name="bathroomId"
                value={bathroom.id}
                required
                defaultChecked={index === 0}
                className="accent-coral"
              />
              {bathroom.label}
            </label>
          ))}
        </fieldset>
      ) : (
        <p className="-mt-1 text-sm text-ink/60">
          This room has its own bathroom, so no need to pick a shared one.
        </p>
      )}

      {state.error && <p className="text-sm text-overdue">{state.error}</p>}
      <button
        type="submit"
        disabled={pending}
        className="rounded-xl bg-coral px-5 py-3 font-medium text-doorframe transition-colors hover:bg-coral/90 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-coral focus-visible:ring-offset-2 focus-visible:ring-offset-hallway disabled:opacity-60"
      >
        {pending ? "Joining…" : "Join house"}
      </button>
    </form>
  );
}
