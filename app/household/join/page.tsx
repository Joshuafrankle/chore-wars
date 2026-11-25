import { redirect } from "next/navigation";
import { SignOutDialog } from "@/app/(app)/sign-out-dialog";
import { createClient } from "@/lib/supabase/server";
import { JoinHouseholdForm } from "./join-household-form";

async function signOut() {
  "use server";
  const supabase = await createClient();
  await supabase.auth.signOut();
  redirect("/login");
}

export default async function JoinHouseholdPage({
  searchParams,
}: {
  searchParams: Promise<{ error?: string }>;
}) {
  const { error } = await searchParams;

  return (
    <main className="relative flex flex-1 flex-col items-center justify-center gap-6 bg-hallway px-6">
      <div className="absolute right-6 top-6">
        <SignOutDialog signOutAction={signOut} />
      </div>
      <div className="w-full max-w-sm">
        <h1 className="mb-2 text-center font-display text-3xl font-semibold tracking-tight text-ink">
          Join your house
        </h1>
        <p className="mb-6 text-center text-ink/70">
          Enter the invite code your house owner gave you.
        </p>
        {error === "invalid" && (
          <p className="mb-4 text-sm text-overdue">
            That house couldn&apos;t be found, or isn&apos;t set up yet. Double-check the code
            with whoever invited you.
          </p>
        )}
        {error === "full" && (
          <p className="mb-4 text-sm text-overdue">
            This house has no rooms left. Check with whoever invited you.
          </p>
        )}
        <JoinHouseholdForm />
      </div>
    </main>
  );
}
