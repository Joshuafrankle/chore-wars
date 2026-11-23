import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import { OnboardingForm } from "./onboarding-form";

type Preview = {
  name: string;
  bathrooms: { id: string; label: string }[];
  rooms: {
    room_number: number;
    has_ensuite_bathroom: boolean;
    has_ensuite_kitchen: boolean;
    taken: boolean;
  }[];
};

export default async function OnboardingPage({ params }: { params: Promise<{ code: string }> }) {
  const { code: rawCode } = await params;
  const code = decodeURIComponent(rawCode);
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  const { data: profile } = await supabase
    .from("profiles")
    .select("household_id, display_name")
    .eq("id", user!.id)
    .single();
  if (profile?.household_id) redirect("/");

  // Non-members can't read households/rooms/bathrooms directly (RLS), so
  // the invite code is the only way in: one RPC returns just what this form needs.
  const { data: preview } = await supabase.rpc("preview_household", { p_invite_code: code });
  const household = preview as Preview | null;

  if (!household || !household.bathrooms.length) redirect("/household/join?error=invalid");

  const availableRooms = household.rooms
    .filter((room) => !room.taken)
    .map((room) => ({
      roomNumber: room.room_number,
      hasEnsuiteBathroom: room.has_ensuite_bathroom,
      hasEnsuiteKitchen: room.has_ensuite_kitchen,
    }));

  if (!availableRooms.length) redirect("/household/join?error=full");

  return (
    <main className="flex flex-1 flex-col items-center justify-center gap-6 bg-hallway px-6 py-10">
      <div className="w-full max-w-sm">
        <h1 className="mb-2 text-center font-display text-3xl font-semibold tracking-tight text-ink">
          Joining {household.name}
        </h1>
        <p className="mb-6 text-center text-ink/70">A few details before you&apos;re in.</p>
        <OnboardingForm
          inviteCode={code}
          defaultName={profile?.display_name ?? ""}
          bathrooms={household.bathrooms}
          availableRooms={availableRooms}
        />
      </div>
    </main>
  );
}
