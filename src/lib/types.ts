export type Role = "resident" | "board" | "treasurer" | "admin";
export type Status = "pending" | "active" | "inactive";
export type AdminSection =
  | "dashboard" | "residents" | "laundry" | "community" | "machines"
  | "messages" | "fees" | "contacts" | "notifications" | "system" | "parking";

export interface Profile {
  id: string;
  brf_id: string;
  full_name: string;
  email: string;
  phone: string | null;
  flat_id: number | null;
  role: Role;
  status: Status;
  language: "sv" | "en";
  show_in_directory: boolean;
  created_at: string;
}

export interface TimeSlot { id: number; name_en: string; name_sv: string; start_time: string; end_time: string }
export interface Booking {
  id: string; code: string; flat_id: number; user_id: string | null; date: string; slot_id: number;
  status: "active" | "completed" | "cancelled" | "no_show"; checked_in_at: string | null; created_at: string;
}
export interface Availability { day: string; slot_id: number; state: "free" | "taken" | "yours" | "closed" | "past"; booking_id: string | null; booking_code: string | null }
export interface Machine { id: number; name: string; kind: string; status: "ok" | "out_of_order" | "maintenance"; note: string | null; sort: number; updated_at: string }
export interface Notice { id: string; category: string; title: string; title_sv: string | null; body: string; body_sv: string | null; important: boolean; pinned: boolean; expires_on: string | null; published_at: string }
export interface Meeting { id: string; title: string; title_sv: string | null; agenda_sv: string | null; starts_at: string; location: string; agenda: string; documents_url: string | null }
export interface ChatRoom { id: string; topic: string; subject: string; flat_ids: number[]; includes_board: boolean; is_public: boolean; channel: string | null; reported: boolean; status: "open" | "resolved"; created_at: string; last_message_at: string }
export interface ChatMessage { id: string; room_id: string; sender_id: string | null; sender_flat: number | null; body: string; hidden: boolean; edited_at: string | null; deleted_at: string | null; pinned: boolean; pinned_at: string | null; created_at: string }
export interface Notification { id: string; kind: string; title_en: string; title_sv: string; body_en: string; body_sv: string; url: string; created_at: string; read_at: string | null }
export interface MyFee { flat_id: number; area_sqm: number; sek_per_sqm: number; monthly_sek: number; payment_ref: string; valid_from: string }
export interface InfoPage { slug: string; kind: string; title_en: string; title_sv: string; body_en: string; body_sv: string }

export interface MeetingMinutes { id: string; title: string; title_sv: string | null; summary: string; summary_sv: string | null; file_url: string | null; held_on: string }
