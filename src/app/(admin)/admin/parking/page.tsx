import { getTranslations } from "next-intl/server";
import { ActionForm, SubmitButton } from "@/components/ui/ActionForm";
import { Card, Empty, PageHead } from "@/components/ui/Card";
import { requireAdmin } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { addParkingSpace, assignParkingSpace, removeParkingSpace } from "../actions";

export default async function ParkingAdmin() {
  await requireAdmin("parking");
  const t = await getTranslations("parking");
  const db = await createClient();
  const [{ data: spaces }, { data: flats }] = await Promise.all([
    db.from("parking_spaces").select("id, label, flat_id").order("label"),
    db.from("flats").select("id").order("id"),
  ]);

  return (
    <>
      <PageHead title={t("title")} sub={t("manageSpaces")} />
      <Card icon="plus" title={t("addSpace")}>
        <ActionForm action={addParkingSpace} resetOnSuccess>
          <label className="f">{t("spaceLabel")}
            <input className="t" name="label" required maxLength={80} />
          </label>
          <SubmitButton className="btn">{t("addSpace")}</SubmitButton>
        </ActionForm>
      </Card>
      <Card icon="parking" title={t("spaces")}>
        {spaces?.length ? (
          <div className="list">
            {spaces.map((space) => (
              <div className="li wrap-row" key={space.id}>
                <b className="grow">{space.label}</b>
                <ActionForm className="wrap-row" action={assignParkingSpace}>
                  <input type="hidden" name="id" value={space.id} />
                  <label className="f">{t("assignedFlat")}
                    <select className="t" name="flat_id" defaultValue={space.flat_id ?? ""}>
                      <option value="">{t("unassigned")}</option>
                      {(flats ?? []).map(({ id }) => <option key={id} value={id}>{id}</option>)}
                    </select>
                  </label>
                  <SubmitButton className="btn sm">{t("save")}</SubmitButton>
                </ActionForm>
                <ActionForm className="inline-form" action={removeParkingSpace}>
                  <input type="hidden" name="id" value={space.id} />
                  <SubmitButton className="btn d sm">{t("remove")}</SubmitButton>
                </ActionForm>
              </div>
            ))}
          </div>
        ) : <Empty>{t("noSpaces")}</Empty>}
      </Card>
    </>
  );
}
