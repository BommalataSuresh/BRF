import { getTranslations } from "next-intl/server";
import { Card, Empty, PageHead } from "@/components/ui/Card";
import { requireActive } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";

export default async function ParkingPage() {
  const profile = await requireActive();
  const t = await getTranslations("parking");
  const db = await createClient();
  const { data: spaces } = profile.flat_id === null ? { data: [] } : await db
    .from("parking_spaces").select("id, label").eq("flat_id", profile.flat_id).order("label");

  return (
    <>
      <PageHead title={t("title")} />
      <Card icon="parking" title={t("yourSpaces")}>
        {spaces?.length ? (
          <ul className="list">
            {spaces.map((space) => <li className="li" key={space.id}>{space.label}</li>)}
          </ul>
        ) : <Empty>{t("noAssignments")}</Empty>}
      </Card>
    </>
  );
}
