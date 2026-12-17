import { getLocale, getTranslations } from "next-intl/server";
import { Card, PageHead } from "@/components/ui/Card";
import { Markdown } from "@/components/ui/Markdown";
import { SectionTabs } from "@/components/shell/SectionTabs";
import { requireActive } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { getSetting, type BuildingSettings } from "@/lib/data";
import type { InfoPage } from "@/lib/types";

export async function InfoBuilding({ embed = false }: { embed?: boolean }) {
  await requireActive();
  const t = await getTranslations("information");
  const locale = await getLocale();
  const supabase = await createClient();
  const [{ data }, building] = await Promise.all([
    supabase.from("info_pages").select("*").eq("kind", "building").order("sort"),
    getSetting<BuildingSettings>("building"),
  ]);
  const pages = (data ?? []) as InfoPage[];
  return (
    <>
      {!embed && <PageHead title={t("buildingTitle")} sub={t("buildingSub")} />}
      {!embed && <SectionTabs />}
      <div className="grid2">
        <Card icon="building" title={building?.name ?? "Resident Hub"}>
          <table className="tb">
            <tbody>
              <tr><th scope="row">{t("address")}</th><td>{building?.address ?? "–"}</td></tr>
              <tr><th scope="row">{t("orgNumber")}</th><td>{building?.org_number ?? "–"}</td></tr>
              <tr><th scope="row">{t("built")}</th><td>{building?.built ?? "–"}</td></tr>
              <tr><th scope="row">{t("floors")}</th><td>{building?.floors ?? "–"}</td></tr>
              <tr><th scope="row">{t("flats")}</th><td>{building?.flats ?? "–"}</td></tr>
            </tbody>
          </table>
        </Card>
        {pages.map((p) => (
          <Card key={p.slug} icon="information" title={locale === "sv" ? p.title_sv : p.title_en}>
            <Markdown text={locale === "sv" ? p.body_sv : p.body_en} />
          </Card>
        ))}
      </div>
    </>
  );
}
