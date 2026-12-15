import { NextResponse } from "next/server";
import { requireOwner } from "@/lib/requireOwner";
import { createAdminClient } from "@/lib/supabase/admin";

export async function POST(request) {
  const auth = await requireOwner();
  if (auth.error) return auth.error;

  let body;
  try {
    body = await request.json();
  } catch {
    return NextResponse.json({ error: "Invalid request." }, { status: 400 });
  }
  const { id } = body;
  if (!id) return NextResponse.json({ error: "id is required." }, { status: 400 });
  if (id === auth.user.id) {
    return NextResponse.json({ error: "You cannot deactivate your own account." }, { status: 400 });
  }

  const admin = createAdminClient();
  const { data: target, error: fetchError } = await admin
    .from("profiles")
    .select("role, is_active")
    .eq("id", id)
    .single();
  if (fetchError || !target) {
    return NextResponse.json({ error: "User not found." }, { status: 404 });
  }
  // Staff only, the same rule delete-staff enforces. With one owner this is
  // moot, but the moment there are two, either could deactivate the other
  // and lock them out of the only screen that could undo it.
  if (target.role !== "staff") {
    return NextResponse.json({ error: "Only staff accounts can be deactivated." }, { status: 400 });
  }

  const nextActive = !target.is_active;

  const { error } = await admin.from("profiles").update({ is_active: nextActive }).eq("id", id);
  if (error) return NextResponse.json({ error: error.message }, { status: 400 });

  // The flag alone only stops the next sign-in and the per-request check in
  // proxy.js. The session a deactivated account already holds keeps its
  // refresh token, so banning the auth user is what actually ends it:
  // Supabase stops refreshing and stops accepting the password. Lifted again
  // on reactivate, or the account could never sign in afterwards.
  //
  // 876000h is 100 years - Supabase has no "forever", and the reactivate
  // path is what ends it, not the clock.
  const { error: banError } = await admin.auth.admin.updateUserById(id, {
    ban_duration: nextActive ? "none" : "876000h",
  });
  if (banError) {
    // Roll the flag back, so the flag and the ban can never disagree: a
    // profile marked inactive with a usable session is the hole this closes,
    // and a reactivated profile that still cannot sign in looks like a
    // broken login. Either way the owner is told, and can try again.
    await admin.from("profiles").update({ is_active: target.is_active }).eq("id", id);
    return NextResponse.json({ error: banError.message }, { status: 400 });
  }

  return NextResponse.json({ ok: true, is_active: nextActive });
}
