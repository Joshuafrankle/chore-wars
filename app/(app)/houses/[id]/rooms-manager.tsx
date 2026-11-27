"use client";

import { useActionState, useOptimistic } from "react";
import { toggleRoomEnsuite, type ActionState } from "../actions";

const initialState: ActionState = {};

type Room = {
  id: string;
  room_number: number;
  has_ensuite_bathroom: boolean;
  has_ensuite_kitchen: boolean;
  occupantName: string | null;
};

function ToggleButton({
  householdId,
  roomId,
  field,
  active,
  label,
}: {
  householdId: string;
  roomId: string;
  field: "has_ensuite_bathroom" | "has_ensuite_kitchen";
  active: boolean;
  label: string;
}) {
  const [state, formAction, pending] = useActionState(toggleRoomEnsuite, initialState);
  // Flips on tap; React drops back to the real `active` when the action ends,
  // so a failed save un-flips itself.
  const [shownActive, setShownActive] = useOptimistic(active);

  return (
    <form
      action={(formData) => {
        setShownActive(!active);
        formAction(formData);
      }}
    >
      <input type="hidden" name="householdId" value={householdId} />
      <input type="hidden" name="roomId" value={roomId} />
      <input type="hidden" name="field" value={field} />
      <input type="hidden" name="value" value={(!active).toString()} />
      <button
        type="submit"
        disabled={pending}
        aria-pressed={shownActive}
        className={`rounded-full px-3 py-1.5 text-xs font-medium transition-colors disabled:opacity-60 ${
          shownActive
            ? "bg-coral text-doorframe hover:bg-coral/90"
            : "border border-ink/15 text-ink/70 hover:bg-hallway"
        }`}
      >
        {label}
      </button>
      {state.error && <p className="mt-1 text-xs text-overdue">{state.error}</p>}
    </form>
  );
}

export function RoomsManager({ householdId, rooms }: { householdId: string; rooms: Room[] }) {
  return (
    <ul className="flex flex-col gap-2">
      {rooms.map((room) => (
        <li key={room.id} className="rounded-xl bg-hallway px-4 py-3">
          <div className="mb-2 flex items-center justify-between">
            <span className="font-medium text-ink">Room {room.room_number}</span>
            <span className="text-sm text-ink/60">{room.occupantName ?? "Empty"}</span>
          </div>
          <div className="flex flex-wrap gap-2">
            <ToggleButton
              householdId={householdId}
              roomId={room.id}
              field="has_ensuite_bathroom"
              active={room.has_ensuite_bathroom}
              label="En-suite bathroom"
            />
            <ToggleButton
              householdId={householdId}
              roomId={room.id}
              field="has_ensuite_kitchen"
              active={room.has_ensuite_kitchen}
              label="En-suite kitchen"
            />
          </div>
        </li>
      ))}
    </ul>
  );
}
