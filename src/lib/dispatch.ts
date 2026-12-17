import "server-only";
import * as webpush from "web-push";
import { Resend } from "resend";
import { createAdminClient } from "@/lib/supabase/admin";

type PushResult = "sent" | "gone" | "failed";
type Delivery = {
  id: string;
  brf_id: string;
  channel: "push" | "email";
  notification_id: string;
  claim_token: string;
  push_results: Record<string, PushResult>;
};
type Outcome = { status: "sent" | "queued" | "failed" | "skipped"; error?: string };
type Subscription = { id: string; endpoint: string; p256dh: string; auth: string };

const SEND_TIMEOUT = 8_000;
const MAX_DELIVERIES = 50;

function retryable(status: number | null | undefined) {
  return status == null || status === 408 || status === 425 || status === 429 || status >= 500;
}

export async function dispatchQueued(deadline: number) {
  const db = createAdminClient();
  const resend = process.env.RESEND_API_KEY ? new Resend(process.env.RESEND_API_KEY) : null;
  const publicKey = process.env.NEXT_PUBLIC_VAPID_PUBLIC_KEY;
  const privateKey = process.env.VAPID_PRIVATE_KEY;
  const vapidDetails = publicKey && privateKey ? {
    subject: process.env.VAPID_SUBJECT ?? "mailto:styrelsen@example.se", publicKey, privateKey,
  } : null;
  const counts = { sent: 0, queued: 0, failed: 0, skipped: 0 };

  async function deliver(d: Delivery): Promise<Outcome> {
    const { data: note } = await db.from("notifications")
      .select("user_id, title_en, title_sv, body_en, body_sv, url")
      .eq("id", d.notification_id).eq("brf_id", d.brf_id).maybeSingle().throwOnError();
    if (!note) return { status: "skipped", error: "Notification removed" };

    const [{ data: profile }, { data: prefs }] = await Promise.all([
      db.from("profiles").select("email, language, status").eq("id", note.user_id)
        .eq("brf_id", d.brf_id).maybeSingle().throwOnError(),
      db.from("notification_preferences").select("email_enabled, push_enabled").eq("user_id", note.user_id)
        .eq("brf_id", d.brf_id).maybeSingle().throwOnError(),
    ]);
    if (profile?.status !== "active") return { status: "skipped", error: "Recipient inactive" };

    const title = profile.language === "sv" ? note.title_sv : note.title_en;
    const body = profile.language === "sv" ? note.body_sv : note.body_en;
    if (d.channel === "email") {
      if (prefs?.email_enabled === false) return { status: "skipped", error: "Email disabled by recipient" };
      if (!resend || !profile.email) return { status: "skipped", error: "Email not configured" };
      const { data: started } = await db.rpc("start_notification_email", { p_id: d.id, p_token: d.claim_token }).throwOnError();
      if (!started) return { status: "failed", error: "Email retry window expired" };
      const { error } = await resend.emails.send({
        from: process.env.EMAIL_FROM ?? "Resident Hub <onboarding@resend.dev>",
        to: profile.email, subject: title,
        text: `${body}\n\n${process.env.NEXT_PUBLIC_APP_URL ?? ""}${note.url}`,
      }, {
        idempotencyKey: `notification/${d.id}`,
        signal: AbortSignal.timeout(SEND_TIMEOUT),
      });
      if (!error) return { status: "sent" };
      const transient = retryable(error.statusCode) || error.name === "concurrent_idempotent_requests";
      return { status: transient ? "queued" : "failed", error: `Email provider: ${error.name}` };
    }

    if (prefs?.push_enabled === false) return { status: "skipped", error: "Push disabled by recipient" };
    if (!vapidDetails) return { status: "skipped", error: "Push not configured" };
    const { data: subscriptions } = await db.from("push_subscriptions").select("id, endpoint, p256dh, auth")
      .eq("user_id", note.user_id).eq("brf_id", d.brf_id).throwOnError();

    const results = d.push_results;
    const payload = JSON.stringify({ title, body, url: note.url, tag: d.id });
    let pending = false;
    for (const sub of (subscriptions ?? []) as Subscription[]) {
      if (results[sub.id]) continue;
      if (Date.now() + SEND_TIMEOUT > deadline) {
        pending = true;
        break;
      }
      let outcome: PushResult;
      try {
        await webpush.sendNotification(
          { endpoint: sub.endpoint, keys: { p256dh: sub.p256dh, auth: sub.auth } },
          payload,
          { vapidDetails, timeout: SEND_TIMEOUT, topic: d.id.replaceAll("-", "") },
        );
        outcome = "sent";
      } catch (error) {
        const status = (error as { statusCode?: number }).statusCode;
        if (retryable(status)) {
          pending = true;
          continue;
        }
        outcome = status === 404 || status === 410 ? "gone" : "failed";
      }
      const { data: recorded } = await db.rpc("record_notification_push_result", {
        p_id: d.id, p_token: d.claim_token, p_subscription: sub.id, p_result: outcome,
      }).throwOnError();
      if (!recorded) throw new Error("Push delivery claim expired");
      results[sub.id] = outcome;

      if (outcome === "gone") {
        await db.from("push_subscriptions").delete().eq("id", sub.id).eq("brf_id", d.brf_id)
          .eq("endpoint", sub.endpoint).eq("p256dh", sub.p256dh).eq("auth", sub.auth).throwOnError();
      }
    }

    if (pending) return { status: "queued", error: "Push delivery incomplete" };
    if (Object.values(results).includes("sent")) return { status: "sent" };
    if (Object.values(results).includes("failed")) return { status: "failed", error: "Push provider rejected delivery" };
    return { status: "skipped", error: "No active push subscriptions" };
  }

  for (let count = 0; count < MAX_DELIVERIES && Date.now() + SEND_TIMEOUT < deadline; count++) {
    const { data } = await db.rpc("claim_notification_delivery").maybeSingle().throwOnError();
    if (!data) break;
    const d = data as Delivery;
    const outcome = await deliver(d);
    const { data: status } = await db.rpc("finish_notification_delivery", {
      p_id: d.id, p_token: d.claim_token, p_outcome: outcome.status, p_error: outcome.error ?? null,
    }).throwOnError();
    if (!status || !(status in counts)) throw new Error("Notification delivery claim expired");
    counts[status as keyof typeof counts]++;
  }
  return counts;
}
