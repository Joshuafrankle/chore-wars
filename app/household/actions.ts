"use server";

import { customAlphabet } from "nanoid";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { ensureDefaultChores } from "@/lib/chores";

// Uppercase, no ambiguous chars (0/O, 1/I) — invite codes get typed by hand.
const generateInviteCode = customAlphabet("23456789ABCDEFGHJKLMNPQRSTUVWXYZ", 6);

export type ActionState = { error?: string };

// Owner-only: configures a house (name, bathroom count, room count, and an
// optional WhatsApp group link) but does not join it as a tenant — an
// owner can manage several houses without ever appearing in any of their
// chore rotations.
export async function createHousehold(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const name = (formData.get("name") as string)?.trim();
  const bathroomCount = Number(formData.get("bathroomCount"));
  const roomCount = Number(formData.get("roomCount"));
  const whatsappLink = (formData.get("whatsappLink") as string)?.trim() || null;

  if (!name) return { error: "Give the house a name." };
  if (!Number.isInteger(bathroomCount) || bathroomCount < 1 || bathroomCount > 10) {
    return { error: "Bathroom count must be a whole number between 1 and 10." };
  }
  if (!Number.isInteger(roomCount) || roomCount < 1 || roomCount > 50) {
    return { error: "Room count must be a whole number between 1 and 50." };
  }
  if (whatsappLink && !/^https?:\/\//i.test(whatsappLink)) {
    return { error: "The WhatsApp link should start with http:// or https://." };
  }

  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const { data: household, error: householdError } = await supabase
    .from("households")
    .insert({
      name,
      invite_code: generateInviteCode(),
      owner_id: user.id,
      room_count: roomCount,
      whatsapp_link: whatsappLink,
    })
    .select("id")
    .single();

  if (householdError || !household) {
    console.error("createHousehold insert failed:", householdError);
    return { error: "Couldn't create the house. Try again." };
  }

  const bathrooms = Array.from({ length: bathroomCount }, (_, i) => ({
    household_id: household.id,
    label: `Bathroom ${i + 1}`,
  }));
  const { error: bathroomError } = await supabase.from("bathrooms").insert(bathrooms);

  if (bathroomError) {
    console.error("createHousehold bathrooms insert failed:", bathroomError);
    return { error: "House created, but couldn't set up its bathrooms. Try again." };
  }

  const rooms = Array.from({ length: roomCount }, (_, i) => ({
    household_id: household.id,
    room_number: i + 1,
  }));
  const { error: roomsError } = await supabase.from("rooms").insert(rooms);

  if (roomsError) {
    console.error("createHousehold rooms insert failed:", roomsError);
    return { error: "House created, but couldn't set up its rooms. Try again." };
  }

  redirect("/");
}

// Step 1 of joining: check the invite code is real, then hand off to
// step 2 (the onboarding form) at /household/join/[code]. Non-members can't
// read households directly (RLS), so this goes through preview_household.
export async function findHouseholdByCode(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const code = (formData.get("inviteCode") as string)?.trim().toUpperCase();
  if (!code) return { error: "Enter an invite code." };

  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const { data: preview } = await supabase.rpc("preview_household", { p_invite_code: code });

  if (!preview) {
    return { error: "No house found with that code. Double-check it and try again." };
  }

  redirect(`/household/join/${encodeURIComponent(code)}`);
}

// Step 2 (onboarding): name, room, and bathroom, then provision the
// household's standing chores if this is the first tenant to need them.
// The join itself is the join_household RPC: it re-validates the code, room
// and bathroom server-side and is the only way to set profiles.household_id
// (direct updates to that column are revoked — see migration 0007).
export async function joinHousehold(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const inviteCode = (formData.get("inviteCode") as string)?.trim();
  const displayName = (formData.get("displayName") as string)?.trim();
  const bathroomId = (formData.get("bathroomId") as string) || null;
  const roomNumber = Number(formData.get("roomNumber"));

  if (!inviteCode) return { error: "Something went wrong. Try again." };
  if (!displayName) return { error: "Enter your name." };
  if (displayName.length > 40) return { error: "Name must be 40 characters or fewer." };
  if (!Number.isInteger(roomNumber) || roomNumber < 1) return { error: "Pick your room." };

  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  const { data: householdId, error: joinError } = await supabase.rpc("join_household", {
    p_invite_code: inviteCode,
    p_display_name: displayName,
    p_room_number: roomNumber,
    p_bathroom_id: bathroomId,
  });

  if (joinError || !householdId) {
    // 23505: someone else claimed that room between loading the form and
    // submitting it (the unique constraint on (household_id, room_number)
    // is the real guard). CW*: validation messages written in the RPC.
    if (joinError?.code === "23505") return { error: "Someone just took that room — pick another." };
    if (joinError?.code?.startsWith("CW")) return { error: joinError.message };
    console.error("join_household failed:", joinError);
    return { error: "Couldn't join the house. Try again." };
  }

  // Now a member, so RLS lets us read our own bathroom's label.
  let bathroom: { id: string; label: string } | null = null;
  if (bathroomId) {
    const { data } = await supabase
      .from("bathrooms")
      .select("id, label")
      .eq("id", bathroomId)
      .eq("household_id", householdId)
      .maybeSingle();
    bathroom = data;
  }

  await ensureDefaultChores(supabase, householdId, bathroom?.id ?? null, bathroom?.label ?? null);

  redirect(`/household/welcome/${householdId}`);
}
