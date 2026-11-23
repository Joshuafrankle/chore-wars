import { NextResponse } from "next/server";
import { requireHouseholdMemberApi } from "@/lib/auth";

// SQLSTATEs raised by complete_assignment (migration 0007) -> HTTP status.
// 22P02 = a malformed uuid in the URL.
const STATUS_BY_CODE: Record<string, number> = {
  CW404: 404,
  CW409: 409,
  CW403: 403,
  "22P02": 404,
};

// The whole completion (lock, cooldown, ledger insert, next turn) is one
// transaction inside the RPC, so there is nothing left to race or half-apply here.
export async function POST(
  _request: Request,
  { params }: { params: Promise<{ assignmentId: string }> },
) {
  const auth = await requireHouseholdMemberApi();
  if (!auth) return NextResponse.json({ error: "Not signed in." }, { status: 401 });
  const { assignmentId } = await params;

  const { data, error } = await auth.supabase.rpc("complete_assignment", {
    p_assignment_id: assignmentId,
  });

  if (error) {
    const status = STATUS_BY_CODE[error.code] ?? 500;
    if (status === 500) console.error("complete_assignment failed:", error);
    return NextResponse.json(
      { error: status === 500 ? "Couldn't log that. Try again." : error.message },
      { status },
    );
  }

  return NextResponse.json(data);
}
