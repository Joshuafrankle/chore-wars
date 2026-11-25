import { redirect } from "next/navigation";
import { isApprovedOwner } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";

// A signed-in user with no house: approved owners go set one up, everyone
// else can only join with an invite code. There is no choice screen.
export default async function HouseholdRouterPage() {
  const supabase = await createClient();
  redirect((await isApprovedOwner(supabase)) ? "/household/new" : "/household/join");
}
