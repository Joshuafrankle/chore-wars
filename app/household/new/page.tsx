import { redirect } from "next/navigation";
import { isApprovedOwner } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { NewHouseholdForm } from "./new-household-form";

export default async function NewHouseholdPage() {
  if (!(await isApprovedOwner(await createClient()))) redirect("/household/join");

  return (
    <main className="flex flex-1 flex-col items-center justify-center gap-6 bg-hallway px-6">
      <div className="w-full max-w-sm">
        <h1 className="mb-6 text-center font-display text-3xl font-semibold tracking-tight text-ink">
          Create a house
        </h1>
        <NewHouseholdForm />
      </div>
    </main>
  );
}
