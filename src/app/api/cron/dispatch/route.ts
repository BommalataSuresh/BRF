import { NextResponse, type NextRequest } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { dispatchQueued } from "@/lib/dispatch";

export const dynamic = "force-dynamic";
export const maxDuration = 120;

export async function GET(request: NextRequest) {
  const secret = process.env.CRON_SECRET;
  if (!secret || request.headers.get("authorization") !== `Bearer ${secret}`) {
    return NextResponse.json({ error: "unauthorized" }, { status: 401 });
  }

  const deadline = Date.now() + 90_000;
  const db = createAdminClient();
  // Queue reminders before claiming deliveries so they can be sent in this run.
  const [laundry] = await Promise.allSettled([db.rpc("run_laundry_jobs").throwOnError()]);
  const [notifications] = await Promise.allSettled([dispatchQueued(deadline)]);
  if (laundry.status === "rejected" || notifications.status === "rejected") {
    console.error("Scheduled job failed", { laundry: laundry.status, notifications: notifications.status });
    return NextResponse.json({
      ok: false,
      laundry: laundry.status,
      notifications: notifications.status,
    }, { status: 500 });
  }
  return NextResponse.json({ ok: true, jobs: laundry.value.data, deliveries: notifications.value });
}
