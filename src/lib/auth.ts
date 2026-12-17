import "server-only";
import { cache } from "react";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import type { AdminSection, Profile } from "@/lib/types";

export const ADMIN_SECTIONS: AdminSection[] = [
  "dashboard", "residents", "laundry", "community", "machines",
  "messages", "fees", "contacts", "notifications", "system", "parking",
];

/** The signed-in user's profile (cached per request). */
export const getProfile = cache(async (): Promise<Profile | null> => {
  const supabase = await createClient();
  const { data: claimsData } = await supabase.auth.getClaims();
  const userId = claimsData?.claims?.sub;
  if (!userId) return null;
  const { data } = await supabase.from("profiles").select("*").eq("id", userId).single();
  return (data as Profile) ?? null;
});

/** Admin sections this user may open. */
export const getAdminSections = cache(async (): Promise<AdminSection[]> => {
  const profile = await getProfile();
  if (!profile || profile.status !== "active") return [];
  if (profile.role === "admin") return ADMIN_SECTIONS;
  if (profile.role === "resident") return [];
  const supabase = await createClient();
  const { data } = await supabase.from("admin_permissions").select("section").eq("user_id", profile.id);
  const sections = (data ?? []).map((r) => r.section as AdminSection);
  if (sections.length && !sections.includes("dashboard")) sections.unshift("dashboard");
  return sections;
});

/** For resident pages: must be signed in and approved. */
export async function requireActive(): Promise<Profile> {
  const profile = await getProfile();
  if (!profile) redirect("/login");
  if (profile.status !== "active") redirect("/pending");
  return profile;
}

/** For admin pages: must have the section. */
export async function requireAdmin(section: AdminSection): Promise<Profile> {
  const profile = await requireActive();
  const sections = await getAdminSections();
  if (!sections.includes(section)) redirect(sections.length ? "/admin" : "/");
  return profile;
}
