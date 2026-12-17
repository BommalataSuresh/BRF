import Link from "next/link";
import { getTranslations } from "next-intl/server";
import { Card, Empty, PageHead } from "@/components/ui/Card";
import { SectionTabs } from "@/components/shell/SectionTabs";
import { requireActive } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";

export const metadata = { title: "Residents" };

export default async function DirectoryPage() {
  const profile = await requireActive();
  const t = await getTranslations("people");
  const supabase = await createClient();
  const { data } = await supabase.rpc("resident_directory");
  const rows = (data ?? []) as { full_name: string; flat_id: number }[];
  const floors = [...new Set(rows.map((r) => Math.floor(r.flat_id / 100)))].sort((a, b) => b - a);
  return (
    <>
      <PageHead title={t("directoryTitle")} sub={t("directorySub")} />
      <SectionTabs />
      {rows.length === 0 ? <Empty>{t("noResidents")}</Empty> : (
        <div className="grid">
          {floors.map((f) => {
            const onFloor = rows.filter((r) => Math.floor(r.flat_id / 100) === f);
            if (!onFloor.length) return null;
            return (
              <Card key={f} icon="building" title={t("floor", { floor: f })}>
                <div className="list">
                  {onFloor.map((r, i) => (
                    <div className="li" key={`${r.flat_id}-${i}`}>
                      <span className="flat">{r.flat_id}</span>
                      <div className="grow"><b>{r.full_name}</b></div>
                      {r.flat_id !== profile.flat_id && (
                        <Link className="btn s sm" href={`/messages?new=1&flat=${r.flat_id}`} aria-label={t("messageFlat", { flat: r.flat_id })}>
                          {t("message")}
                        </Link>
                      )}
                    </div>
                  ))}
                </div>
              </Card>
            );
          })}
        </div>
      )}
      <p className="muted">{t("directoryNote")} <Link className="link" href="/settings">{t("changeVisibility")}</Link></p>
    </>
  );
}
