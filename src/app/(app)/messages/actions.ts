"use server";
import { redirect } from "next/navigation";
import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { errorKey } from "@/lib/errors";
import type { ActionState } from "@/components/ui/ActionForm";

import { TOPICS } from "@/lib/chat";
import { requireActive } from "@/lib/auth";

async function me() {
  const profile = await requireActive();
  return { supabase: await createClient(), profile };
}

/** Starts a private direct message to one flat or to the board. Only flat numbers are shown. */
export async function startChat(_: ActionState, formData: FormData): Promise<ActionState> {
  const topic = String(formData.get("topic"));
  const body = String(formData.get("body") ?? "").trim();
  const to = String(formData.get("to") ?? "");
  const toBoard = to === "board";
  const target = Number(to);
  if (!TOPICS.includes(topic as (typeof TOPICS)[number])) return { ok: false, error: "ERR_TOPIC" };
  if (body.length < 1) return { ok: false, error: "ERR_MESSAGE" };
  if (body.length > 2000) return { ok: false, error: "ERR_TOO_LONG" };
  if (!toBoard && (!Number.isInteger(target) || target < 1 || target > 32767)) return { ok: false, error: "ERR_CHAT_TARGET" };
  const { supabase, profile } = await me();
  if (!profile.flat_id) return { ok: false, error: "ERR_NOT_ACTIVE" };
  if (!toBoard) {
    const { data } = await supabase.from("flats").select("id").eq("id", target).maybeSingle();
    if (!data || target === profile.flat_id) return { ok: false, error: "ERR_CHAT_TARGET" };
  }

  const { data: room, error } = await supabase
    .from("chat_rooms")
    .insert({ topic, subject: "", flat_ids: toBoard ? [profile.flat_id] : [profile.flat_id, target], includes_board: toBoard, created_by: profile.id })
    .select("id").single();
  if (error || !room) return { ok: false, error: errorKey(error?.message) };
  const { error: e2 } = await supabase.from("chat_messages").insert({ room_id: room.id, sender_id: profile.id, sender_flat: profile.flat_id, body });
  if (e2) return { ok: false, error: errorKey(e2.message) };
  revalidatePath("/messages");
  redirect(`/messages?dm=${room.id}`);
}

export async function sendMessage(_: ActionState, formData: FormData): Promise<ActionState> {
  const roomId = String(formData.get("room_id"));
  const body = String(formData.get("body") ?? "").trim();
  const asBoard = formData.get("as_board") === "on";
  if (!body) return { ok: false, error: "ERR_MESSAGE" };
  if (body.length > 2000) return { ok: false, error: "ERR_TOO_LONG" };
  const { supabase, profile } = await me();
  const { error } = await supabase.from("chat_messages").insert({
    room_id: roomId, sender_id: profile.id, sender_flat: asBoard ? null : profile.flat_id, body,
  });
  if (error) return { ok: false, error: errorKey(error.message) };
  revalidatePath("/messages");
  return { ok: true, at: Date.now() };
}

export async function setRoomStatus(_: ActionState, formData: FormData): Promise<ActionState> {
  const roomId = String(formData.get("room_id"));
  const status = formData.get("status") === "resolved" ? "resolved" : "open";
  const supabase = await createClient();
  const { error } = await supabase.from("chat_rooms").update({ status }).eq("id", roomId);
  if (error) return { ok: false, error: errorKey(error.message) };
  revalidatePath("/messages");
  return { ok: true };
}

/** Pins or unpins a message in the building chat. The database allows admins only. */
export async function pinMessage(_: ActionState, formData: FormData): Promise<ActionState> {
  const id = String(formData.get("id"));
  const pinned = formData.get("pin") === "1";
  const supabase = await createClient();
  const { error } = await supabase.rpc("pin_message", { p_id: id, p_pinned: pinned });
  if (error) return { ok: false, error: errorKey(error.message) };
  revalidatePath("/messages");
  return { ok: true };
}

/** A flat in a direct message reports it, so the board can read it too. */
export async function reportRoom(_: ActionState, formData: FormData): Promise<ActionState> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("report_room", { p_room: String(formData.get("room_id")) });
  if (error) return { ok: false, error: errorKey(error.message) };
  revalidatePath("/messages");
  return { ok: true };
}

/** Edits your own message (database allows the sender, for 15 minutes). */
export async function editMessage(_: ActionState, formData: FormData): Promise<ActionState> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("edit_message", { p_id: String(formData.get("id")), p_body: String(formData.get("body") ?? "") });
  if (error) return { ok: false, error: errorKey(error.message) };
  revalidatePath("/messages");
  return { ok: true, at: Date.now() };
}

/** Deletes your own message (or any message, for an admin). The text is removed, a notice stays. */
export async function deleteMessage(_: ActionState, formData: FormData): Promise<ActionState> {
  const supabase = await createClient();
  const { error } = await supabase.rpc("delete_message", { p_id: String(formData.get("id")) });
  if (error) return { ok: false, error: errorKey(error.message) };
  revalidatePath("/messages");
  return { ok: true };
}
