"use server";
import { revalidatePath } from "next/cache";
import { getTranslations } from "next-intl/server";
import { createClient } from "@/lib/supabase/server";
import { requireAdmin } from "@/lib/auth";
import { errorKey } from "@/lib/errors";
import type { AdminSection } from "@/lib/types";
import type { ActionState } from "@/components/ui/ActionForm";

const str = (f: FormData, k: string) => String(f.get(k) ?? "").trim();
const opt = (f: FormData, k: string) => str(f, k) || null;

async function ctx(section: AdminSection) {
  await requireAdmin(section); // role check in the app; row-level security checks again in the database
  return createClient();
}
async function done(path: string): Promise<ActionState> {
  revalidatePath(path);
  revalidatePath("/", "layout");
  const t = await getTranslations("admin");
  return { ok: true, message: t("saved") };
}
const fail = (e: { message: string }): ActionState => ({ ok: false, error: errorKey(e.message) });

// Residents ------------------------------------------------------------------
export async function setStatus(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("residents");
  const { error } = await db.rpc("set_resident_status", { p_user: str(f, "id"), p_status: str(f, "status") });
  return error ? fail(error) : done("/admin/residents");
}
export async function setRole(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("system");
  const role = str(f, "role");
  if (!["resident", "board", "treasurer", "admin"].includes(role)) return { ok: false, error: "ERR_UNKNOWN" };
  const { error } = await db.rpc("set_resident_role", {
    p_user: str(f, "id"), p_role: role, p_sections: f.getAll("sections").map(String),
  });
  return error ? fail(error) : done("/admin/residents");
}

export async function addFlat(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("residents");
  const id = Number(str(f, "flat_id"));
  const inputArea = str(f, "area_sqm");
  const area = inputArea ? Number(inputArea.replace(",", ".")) : null;
  if (!Number.isInteger(id) || id < 1 || id > 32767 || (area !== null && (!Number.isFinite(area) || area <= 0 || area > 99999.9))) {
    return { ok: false, error: "ERR_FLAT" };
  }
  const { error } = await db.from("flats").insert({ id, area_sqm: area, payment_ref: str(f, "payment_ref") });
  if (error?.code === "23505") return { ok: false, error: "ERR_FLAT_EXISTS" };
  return error ? fail(error) : done("/admin/residents");
}

export async function assignFlat(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("residents");
  const { error } = await db.rpc("assign_resident_flat", { p_user: str(f, "id"), p_flat: Number(str(f, "flat_id")) });
  return error ? fail(error) : done("/admin/residents");
}

// Parking --------------------------------------------------------------------
export async function addParkingSpace(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("parking");
  const label = str(f, "label");
  if (!label || label.length > 80) return { ok: false, error: "ERR_REQUIRED" };
  const { error } = await db.from("parking_spaces").insert({ label });
  if (error?.code === "23505") return { ok: false, error: "ERR_PARKING_EXISTS" };
  return error ? fail(error) : done("/admin/parking");
}

export async function assignParkingSpace(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("parking");
  const flat = str(f, "flat_id");
  const { data, error } = await db.from("parking_spaces").update({ flat_id: flat ? Number(flat) : null })
    .eq("id", str(f, "id")).select("id").maybeSingle();
  if (error?.code === "23503") return { ok: false, error: "ERR_FLAT" };
  if (error) return fail(error);
  return data ? done("/admin/parking") : { ok: false, error: "ERR_NOT_FOUND" };
}

export async function removeParkingSpace(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("parking");
  const { data, error } = await db.from("parking_spaces").delete().eq("id", str(f, "id")).select("id").maybeSingle();
  if (error) return fail(error);
  return data ? done("/admin/parking") : { ok: false, error: "ERR_NOT_FOUND" };
}

// Laundry --------------------------------------------------------------------
export async function blockRoom(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("laundry");
  const slot = str(f, "slot");
  const { error } = await db.rpc("block_room", { p_date: str(f, "date"), p_slot: slot ? Number(slot) : null, p_reason: str(f, "reason") });
  return error ? fail(error) : done("/admin/laundry");
}
export async function removeBlock(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("laundry");
  const { error } = await db.from("maintenance_blocks").delete().eq("id", str(f, "id"));
  return error ? fail(error) : done("/admin/laundry");
}
export async function saveLaundrySettings(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("laundry");
  const num = (k: string, min: number, max: number) => Math.min(max, Math.max(min, Number(str(f, k)) || min));
  const value = {
    open: f.get("open") === "on", days_ahead: num("days_ahead", 1, 90), per_week: num("per_week", 1, 7),
    cancel_hours: num("cancel_hours", 0, 48), grace_minutes: num("grace_minutes", 5, 60),
  };
  const { error } = await db.from("app_settings").upsert({ key: "laundry", value, updated_at: new Date().toISOString() }, { onConflict: "brf_id,key" });
  return error ? fail(error) : done("/admin/laundry");
}

// Community ------------------------------------------------------------------
export async function createNotice(_: ActionState, f: FormData): Promise<ActionState> {
  if ((str(f, "title") || str(f, "title_sv")).length < 3 || !(str(f, "body") || str(f, "body_sv"))) return { ok: false, error: "ERR_REQUIRED" };
  const db = await ctx("community");
  const { data: { user } } = await db.auth.getUser();
  const { error } = await db.from("notices").insert({
    category: str(f, "category"), title: str(f, "title") || str(f, "title_sv"), title_sv: opt(f, "title_sv"),
    body: str(f, "body") || str(f, "body_sv"), body_sv: opt(f, "body_sv"),
    important: f.get("important") === "on", pinned: f.get("pinned") === "on", expires_on: opt(f, "expires_on"), created_by: user!.id,
  });
  return error ? fail(error) : done("/admin/community");
}
export async function createMeeting(_: ActionState, f: FormData): Promise<ActionState> {
  if (!(str(f, "title") || str(f, "title_sv")) || !str(f, "location")) return { ok: false, error: "ERR_REQUIRED" };
  const db = await ctx("community");
  const { data: { user } } = await db.auth.getUser();
  // The form sends Stockholm wall-clock time; convert with the database's time zone.
  const local = str(f, "starts_at");
  if (!local) return { ok: false, error: "ERR_REQUIRED" };
  const { data: ts } = await db.rpc("stockholm_to_utc", { p_local: local });
  const { error } = await db.from("meetings").insert({
    title: str(f, "title") || str(f, "title_sv"), title_sv: opt(f, "title_sv"), starts_at: ts ?? local, location: str(f, "location"),
    agenda: str(f, "agenda") || str(f, "agenda_sv"), agenda_sv: opt(f, "agenda_sv"),
    documents_url: opt(f, "documents_url"), created_by: user!.id,
  });
  return error ? fail(error) : done("/admin/community");
}
export async function createMinutes(_: ActionState, f: FormData): Promise<ActionState> {
  if (!(str(f, "title") || str(f, "title_sv")) || !str(f, "held_on")) return { ok: false, error: "ERR_REQUIRED" };
  const db = await ctx("community");
  const { error } = await db.from("meeting_minutes").insert({
    title: str(f, "title") || str(f, "title_sv"), title_sv: opt(f, "title_sv"), summary: str(f, "summary") || str(f, "summary_sv"), summary_sv: opt(f, "summary_sv"),
    file_url: opt(f, "file_url"), held_on: str(f, "held_on"),
  });
  return error ? fail(error) : done("/admin/community");
}
export async function deleteRow(_: ActionState, f: FormData): Promise<ActionState> {
  const table = str(f, "table");
  const map: Record<string, [AdminSection, string]> = {
    notices: ["community", "/admin/community"], meetings: ["community", "/admin/community"], meeting_minutes: ["community", "/admin/community"],
    board_members: ["contacts", "/admin/community"], contacts: ["contacts", "/admin/community"],
    laundry_machines: ["machines", "/admin/laundry"], fee_rates: ["fees", "/admin/settings"],
  };
  const target = map[table];
  if (!target) return { ok: false, error: "ERR_UNKNOWN" };
  const db = await ctx(target[0]);
  const { error } = await db.from(table).delete().eq("id", str(f, "id"));
  return error ? fail(error) : done(target[1]);
}

// Machines -------------------------------------------------------------------
export async function addMachine(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("machines");
  const { error } = await db.from("laundry_machines").insert({ name: str(f, "name"), kind: str(f, "kind"), sort: Number(str(f, "sort")) || 9 });
  return error ? fail(error) : done("/admin/laundry");
}
export async function setMachineStatus(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("machines");
  const { error } = await db.from("laundry_machines").update({ status: str(f, "status"), note: opt(f, "note"), updated_at: new Date().toISOString() }).eq("id", Number(str(f, "id")));
  return error ? fail(error) : done("/admin/laundry");
}
export async function setReportStatus(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("machines");
  const status = str(f, "status");
  const { error } = await db.from("machine_reports").update({ status, resolved_at: status === "resolved" ? new Date().toISOString() : null }).eq("id", str(f, "id"));
  return error ? fail(error) : done("/admin/laundry");
}

// Messages -------------------------------------------------------------------
export async function hideMessage(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("messages");
  const { error } = await db.from("chat_messages").update({ hidden: f.get("hide") === "1" }).eq("id", str(f, "id"));
  return error ? fail(error) : done("/admin/messages");
}

// Fees -----------------------------------------------------------------------
export async function addFeeRate(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("fees");
  const { error } = await db.from("fee_rates").insert({
    valid_from: str(f, "valid_from"), sek_per_sqm: Number(str(f, "sek_per_sqm").replace(",", ".")),
    change_pct: str(f, "change_pct") ? Number(str(f, "change_pct").replace(",", ".")) : null, note: str(f, "note"),
  });
  return error ? fail(error) : done("/admin/settings");
}
export async function saveFeeSettings(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("fees");
  const value = { due_day: "last", bankgiro: str(f, "bankgiro"), recipient: str(f, "recipient"), autogiro: f.get("autogiro") === "on", treasurer_email: str(f, "treasurer_email") };
  const { error } = await db.from("app_settings").upsert({ key: "fees", value, updated_at: new Date().toISOString() }, { onConflict: "brf_id,key" });
  return error ? fail(error) : done("/admin/settings");
}
/** Treasurer only: row-level security rejects everyone else. */
export async function recordPayment(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("fees");
  const { data: { user } } = await db.auth.getUser();
  const period = str(f, "period") + "-01";
  const { error } = await db.from("payment_records").upsert({
    flat_id: Number(str(f, "flat_id")), period, amount_sek: Number(str(f, "amount_sek").replace(",", ".")),
    paid_on: opt(f, "paid_on"), note: str(f, "note"), recorded_by: user!.id,
  }, { onConflict: "brf_id,flat_id,period" });
  return error ? fail(error) : done("/admin/settings");
}

// Contacts -------------------------------------------------------------------
export async function addBoardMember(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("contacts");
  const consent = f.get("consent") === "on";
  const { error } = await db.from("board_members").insert({
    name: str(f, "name"), role_title: str(f, "role_title"), flat_id: str(f, "flat_id") ? Number(str(f, "flat_id")) : null,
    phone: consent ? opt(f, "phone") : null, email: consent ? opt(f, "email") : null, consent, sort: Number(str(f, "sort")) || 9,
  });
  return error ? fail(error) : done("/admin/community");
}
export async function addContact(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("contacts");
  const { error } = await db.from("contacts").insert({
    kind: str(f, "kind"), name: str(f, "name"), description: str(f, "description"), phone: opt(f, "phone"), email: opt(f, "email"), url: opt(f, "url"), sort: Number(str(f, "sort")) || 9,
  });
  return error ? fail(error) : done("/admin/community");
}

// Notifications --------------------------------------------------------------
export async function retryDelivery(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("notifications");
  const { error } = await db.rpc("retry_notification_delivery", { p_id: str(f, "id") });
  return error ? fail(error) : done("/admin/settings");
}

// System ---------------------------------------------------------------------
export async function saveInfoPage(_: ActionState, f: FormData): Promise<ActionState> {
  const db = await ctx("system");
  const { error } = await db.from("info_pages").update({
    title_en: str(f, "title_en"), title_sv: str(f, "title_sv"), body_en: str(f, "body_en"), body_sv: str(f, "body_sv"),
  }).eq("slug", str(f, "slug"));
  return error ? fail(error) : done("/admin/settings");
}
