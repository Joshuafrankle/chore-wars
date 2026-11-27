"use server";

import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";

export type ActionState = { error?: string };

// Used both by a tenant leaving and by an owner removing a tenant. Who may
// remove whom is decided by the remove_member database function, not here.
export async function removeMember(
  _prevState: ActionState | undefined,
  formData: FormData,
): Promise<ActionState> {
  const userId = formData.get("userId") as string;
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) redirect("/login");

  // Read the house before the removal clears it, to know where to send an owner.
  const { data: member } = await supabase
    .from("profiles")
    .select("household_id")
    .eq("id", userId)
    .maybeSingle();

  const { error } = await supabase.rpc("remove_member", { p_user: userId });
  if (error) {
    if (error.code === "CW403") return { error: error.message };
    console.error("remove_member failed:", error);
    return { error: "Couldn't do that. Try again." };
  }

  redirect(userId === user.id ? "/" : `/houses/${member?.household_id}`);
}
