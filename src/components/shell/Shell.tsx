import { getTranslations } from "next-intl/server";
import { Sidebar } from "@/components/shell/Sidebar";
import { TabBar } from "@/components/shell/TabBar";
import { TopBar } from "@/components/shell/TopBar";
import { getAdminSections, requireActive } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import type { Notification } from "@/lib/types";

export const BUILDING_FALLBACK = "Resident Hub";

/** The app frame: side menu (computer), top bar, bottom tab bar (phone). */
export async function Shell({ mode, children }: { mode: "resident" | "admin"; children: React.ReactNode }) {
  const profile = await requireActive();
  const adminSections = await getAdminSections();
  const supabase = await createClient();
  const t = await getTranslations("roles");

  const [{ data: notes }, { count }, { data: building }] = await Promise.all([
    supabase.from("notifications").select("*").eq("user_id", profile.id).order("created_at", { ascending: false }).limit(6),
    supabase.from("notifications").select("id", { count: "exact", head: true }).eq("user_id", profile.id).is("read_at", null),
    supabase.from("app_settings").select("value").eq("key", "building").maybeSingle(),
  ]);

  const buildingName = (building?.value as { name?: string } | null)?.name ?? BUILDING_FALLBACK;
  const initials = profile.full_name.split(/\s+/).filter(Boolean).map((p) => p[0]).slice(0, 2).join("").toUpperCase() || "?";
  const subtitle = `${t(profile.role)} · ${t("flat", { flat: profile.flat_id ?? "–" })}`;

  return (
    <>
      <a href="#main" className="sr-only">Skip to content</a>
      <div className={`app${mode === "admin" ? " admin" : ""}`}>
        <Sidebar mode={mode} buildingName={buildingName} adminSections={adminSections} userLine={`${profile.full_name} · ${subtitle}`} />
        <main className="main" id="main">
          <div className="wrap">
            <TopBar
              userId={profile.id}
              initials={initials}
              name={profile.full_name}
              subtitle={subtitle}
              notifications={(notes ?? []) as Notification[]}
              unread={count ?? 0}
              isAdmin={adminSections.length > 0}
            />
            {children}
          </div>
        </main>
      </div>
      <TabBar mode={mode} />
    </>
  );
}
