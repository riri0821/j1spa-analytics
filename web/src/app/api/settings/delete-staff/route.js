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
    return NextResponse.json({ error: "You cannot delete your own account." }, { status: 400 });
  }

  const admin = createAdminClient();
  const { data: target, error: fetchError } = await admin.from("profiles").select("role").eq("id", id).single();
  if (fetchError || !target) {
    return NextResponse.json({ error: "User not found." }, { status: 404 });
  }
  if (target.role !== "staff") {
    return NextResponse.json({ error: "Only staff accounts can be deleted." }, { status: 400 });
  }

  // Reassign their sale/service/stock-movement history to null (read as
  // "Former staff" in the UI) before deleting - deleting the auth user would
  // otherwise fail on the foreign key, and silently orphaning history
  // without accounting for it would falsify past reports.
  //
  // services.user_id references profiles(id) with no ON DELETE action (see
  // sql/migrations/013_add_services.sql), exactly like the other two, so it
  // has to be cleared here as well. It was missed, which made deleting any
  // staff member who had recorded a service fail on that foreign key - after
  // their sales and stock movements had already been handed to "Former
  // staff", so the account survived with its history detached from it.
  //
  // Each update is checked before the next one runs: there is no transaction
  // across these calls, so stopping at the first failure is what keeps the
  // damage to the tables already done rather than adding to it.
  const tables = [
    ["sales", "sales"],
    ["services", "services"],
    ["stock_movements", "stock movements"],
  ];

  let reassigned = 0;
  for (const [table, label] of tables) {
    const { count, error: updateError } = await admin
      .from(table)
      .update({ user_id: null })
      .eq("user_id", id)
      .select("*", { count: "exact", head: true });
    if (updateError) {
      return NextResponse.json(
        { error: `Could not reassign this account's ${label}: ${updateError.message}` },
        { status: 400 }
      );
    }
    reassigned += count ?? 0;
  }

  const { error: deleteError } = await admin.auth.admin.deleteUser(id);
  if (deleteError) return NextResponse.json({ error: deleteError.message }, { status: 400 });

  return NextResponse.json({ ok: true, reassigned });
}
