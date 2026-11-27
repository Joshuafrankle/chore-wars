"use server";

import { redirect } from "next/navigation";
import { requireHouseholdOwner } from "@/lib/auth";

export type ActionState = { error?: string };

// Bathrooms aren't a plain count here — they're individual labeled rows
// tenants get assigned to, each with its own chore history — so they get
// their own add/remove actions below instead of a number field on this
// form. Name, room count, and the WhatsApp link have no such dependency.
export async function updateHousehold(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const householdId = formData.get("householdId") as string;
  const name = (formData.get("name") as string)?.trim();
  const roomCount = Number(formData.get("roomCount"));
  const whatsappLink = (formData.get("whatsappLink") as string)?.trim() || null;

  if (!name) return { error: "Give the house a name." };
  if (!Number.isInteger(roomCount) || roomCount < 1 || roomCount > 50) {
    return { error: "Room count must be a whole number between 1 and 50." };
  }
  if (whatsappLink && !/^https?:\/\//i.test(whatsappLink)) {
    return { error: "The WhatsApp link should start with http:// or https://." };
  }

  const { supabase, household } = await requireHouseholdOwner(householdId);

  const { data: highestRoom } = await supabase
    .from("profiles")
    .select("room_number")
    .eq("household_id", householdId)
    .order("room_number", { ascending: false })
    .limit(1)
    .maybeSingle();

  if (highestRoom?.room_number && roomCount < highestRoom.room_number) {
    return {
      error: `Can't be lower than ${highestRoom.room_number} — a tenant already occupies that room.`,
    };
  }

  const { error } = await supabase
    .from("households")
    .update({ name, room_count: roomCount, whatsapp_link: whatsappLink })
    .eq("id", household.id);

  if (error) return { error: "Couldn't save changes. Try again." };

  // Keep the rooms table in sync with the new count — add rows for newly
  // available room numbers, drop rows beyond the new cap (safe: the check
  // above already guarantees nothing above the new cap is occupied).
  const { data: existingRooms } = await supabase
    .from("rooms")
    .select("room_number")
    .eq("household_id", household.id);

  const existingNumbers = new Set((existingRooms ?? []).map((r) => r.room_number));
  const toAdd = Array.from({ length: roomCount }, (_, i) => i + 1)
    .filter((n) => !existingNumbers.has(n))
    .map((n) => ({ household_id: household.id, room_number: n }));
  const toRemove = [...existingNumbers].filter((n) => n > roomCount);

  if (toAdd.length) await supabase.from("rooms").insert(toAdd);
  if (toRemove.length) {
    await supabase.from("rooms").delete().eq("household_id", household.id).in("room_number", toRemove);
  }

  redirect(`/houses/${household.id}`);
}

export async function toggleRoomEnsuite(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const householdId = formData.get("householdId") as string;
  const roomId = formData.get("roomId") as string;
  const field = formData.get("field") as string;
  const value = formData.get("value") === "true";

  if (field !== "has_ensuite_bathroom" && field !== "has_ensuite_kitchen") {
    return { error: "Something went wrong. Try again." };
  }

  const { supabase, household } = await requireHouseholdOwner(householdId);

  const { error } = await supabase
    .from("rooms")
    .update({ [field]: value })
    .eq("id", roomId)
    .eq("household_id", household.id);

  if (error) return { error: "Couldn't save that. Try again." };

  redirect(`/houses/${household.id}`);
}

export async function deleteHousehold(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const householdId = formData.get("householdId") as string;
  const { supabase, household } = await requireHouseholdOwner(householdId);

  const { data: memberCount } = await supabase.rpc("household_member_count", {
    target_household_id: household.id,
  });

  if ((memberCount ?? 0) > 0) {
    return { error: "Remove all tenants before deleting this house." };
  }

  const { error } = await supabase.from("households").delete().eq("id", household.id);
  if (error) return { error: "Couldn't delete the house. Try again." };

  redirect("/");
}

export async function addBathroom(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const householdId = formData.get("householdId") as string;
  const { supabase, household } = await requireHouseholdOwner(householdId);

  // Highest number + 1, not count + 1: after a removal, count repeats a label.
  const { data: existing } = await supabase
    .from("bathrooms")
    .select("label")
    .eq("household_id", household.id);
  const highest = Math.max(0, ...(existing ?? []).map((b) => Number(/\d+$/.exec(b.label)?.[0] ?? 0)));

  const { error } = await supabase
    .from("bathrooms")
    .insert({ household_id: household.id, label: `Bathroom ${highest + 1}` });

  if (error) return { error: "Couldn't add a bathroom. Try again." };

  redirect(`/houses/${household.id}`);
}

// An unoccupied bathroom can be removed only if nobody ever completed its
// chore: points history is never cascaded away (migration 0012).
export async function removeBathroom(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const householdId = formData.get("householdId") as string;
  const bathroomId = formData.get("bathroomId") as string;
  const { supabase, household } = await requireHouseholdOwner(householdId);

  const { count } = await supabase
    .from("profiles")
    .select("id", { count: "exact", head: true })
    .eq("bathroom_id", bathroomId);

  if ((count ?? 0) > 0) {
    return { error: "Someone's still assigned to that bathroom — move them first." };
  }

  const { error } = await supabase
    .from("bathrooms")
    .delete()
    .eq("id", bathroomId)
    .eq("household_id", household.id);

  if (error?.code === "23503") {
    return { error: "That bathroom has points history, so it can't be removed." };
  }
  if (error) return { error: "Couldn't remove that bathroom. Try again." };

  redirect(`/houses/${household.id}`);
}
