import Link from "next/link";
import { getLocale, getTranslations } from "next-intl/server";
import { Card, Chip, Empty, PageHead } from "@/components/ui/Card";
import { ActionForm, SubmitButton } from "@/components/ui/ActionForm";
import { getAdminSections, requireAdmin } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { formatDateTime } from "@/lib/time";
import type { Profile } from "@/lib/types";
import { addFlat, assignFlat, setRole, setStatus } from "../actions";

export const metadata = { title: "Residents" };
const SECTION_LIST = ["residents", "laundry", "community", "machines", "messages", "fees", "contacts", "notifications", "parking"] as const;

export default async function ResidentsAdmin() {
  const me = await requireAdmin("residents");
  const t = await getTranslations("admin");
  const tr = await getTranslations("roles");
  const locale = await getLocale();
  const canRoles = (await getAdminSections()).includes("system");
  const db = await createClient();
  const [{ data }, { data: perms }, { data: flats }, { data: brf }] = await Promise.all([
    db.from("profiles").select("*").order("flat_id"),
    db.from("admin_permissions").select("user_id, section"),
    db.from("flats").select("id").order("id"),
    db.from("brfs").select("slug").eq("id", me.brf_id).single(),
  ]);
  const all = (data ?? []) as Profile[];
  const pending = all.filter((p) => p.status === "pending");
  const others = all.filter((p) => p.status !== "pending");
  const action = (p: Profile, status: string, label: string, cls = "btn sm") => (
    <ActionForm action={setStatus} className="inline-form">
      <input type="hidden" name="id" value={p.id} /><input type="hidden" name="status" value={status} />
      <SubmitButton className={cls}>{label}</SubmitButton>
    </ActionForm>
  );
  const flatEditor = (p: Profile) => (
    <ActionForm action={assignFlat} className="wrap-row">
      <input type="hidden" name="id" value={p.id} />
      <label className="f">{t("flat")}
        <select className="t" name="flat_id" defaultValue={p.flat_id ?? ""} required>
          <option value="" disabled>{t("selectFlat")}</option>
          {(flats ?? []).map(({ id }) => <option key={id} value={id}>{id}</option>)}
        </select>
      </label>
      <SubmitButton className="btn s sm">{t("assignFlat")}</SubmitButton>
    </ActionForm>
  );
  return (
    <>
      <PageHead title={t("residentsTitle")} sub={t("residentsSub")} />
      {me.role === "admin" && !me.phone && <p><Link className="link" href="/settings/account">{t("addAdminMobile")}</Link></p>}
      <Card icon="building" title={t("associationFlats")}>
        {brf && <p className="muted">{t("signupLink")} <Link className="link" href={`/signup?brf=${brf.slug}`}>{`/signup?brf=${brf.slug}`}</Link></p>}
        <ActionForm action={addFlat} resetOnSuccess>
          <div className="grid2">
            <label className="f">{t("flat")}<input className="t" name="flat_id" type="number" min={1} max={32767} required /></label>
            <label className="f">{t("flatArea")}<input className="t" name="area_sqm" type="number" min={0.1} max={99999.9} step={0.1} /></label>
            <label className="f">{t("paymentReference")}<input className="t" name="payment_ref" maxLength={100} /></label>
          </div>
          <SubmitButton className="btn">{t("addFlat")}</SubmitButton>
        </ActionForm>
      </Card>
      <Card icon="user" title={t("waiting")} warn={pending.length > 0}>
        {pending.length === 0 ? <Empty>{t("nobodyWaiting")}</Empty> : (
          <div className="list">
            {pending.map((p) => (
              <div className="li" key={p.id} style={{ flexWrap: "wrap" }}>
                <span className="flat">{p.flat_id ?? "?"}</span>
                <div className="grow"><b>{p.full_name}</b><div className="muted">{p.email} · {formatDateTime(p.created_at, locale)}</div></div>
                {p.flat_id !== null && action(p, "active", t("approve"))}{action(p, "inactive", t("reject"), "btn d sm")}
                <div style={{ width: "100%" }}>{flatEditor(p)}</div>
              </div>
            ))}
          </div>
        )}
      </Card>
      <Card icon="people" title={t("allResidents")}>
        {me.role === "admin" && <p className="muted">{t("adminPositions", { count: all.filter((p) => p.role === "admin").length })}</p>}
        <div className="list">
          {others.map((p) => {
            const mine = (perms ?? []).filter((x) => x.user_id === p.id).map((x) => x.section as string);
            return (
              <div className="li" key={p.id} style={{ flexWrap: "wrap" }}>
                <span className="flat">{p.flat_id ?? "–"}</span>
                <div className="grow"><b>{p.full_name}</b><div className="muted">{p.email} · {tr(p.role)}</div></div>
                <Chip kind={p.status === "active" ? "good" : "taken"}>{t(`status.${p.status}`)}</Chip>
                {p.id !== me.id && (p.role !== "admin" || me.role === "admin") && (p.status === "active"
                  ? action(p, "inactive", t("deactivate"), "btn d sm")
                  : (p.flat_id !== null || p.role === "admin") && action(p, "active", t("reactivate")))}
                {(p.role !== "admin" || me.role === "admin") && (
                  <details style={{ width: "100%" }}>
                    <summary className="link">{t("assignFlat")}</summary>
                    {flatEditor(p)}
                  </details>
                )}
                {canRoles && p.id !== me.id && (p.status === "active" || p.role === "admin") && (p.role !== "admin" || me.role === "admin") && (
                  <details style={{ width: "100%" }}>
                    <summary className="link">{t("roleAccess")}</summary>
                    <ActionForm action={setRole}>
                      <input type="hidden" name="id" value={p.id} />
                      <label className="f">{t("role")}
                        <select className="t" name="role" defaultValue={p.role}>
                          {(["resident", "board", "treasurer", "admin"] as const).filter((r) => r !== "admin" || me.role === "admin").map((r) => <option key={r} value={r}>{tr(r)}</option>)}
                        </select>
                      </label>
                      <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
                        <legend className="muted">{t("sectionsLegend")}</legend>
                        <div className="wrap-row">
                          {SECTION_LIST.map((s) => (
                            <label className="check" key={s}><input type="checkbox" name="sections" value={s} defaultChecked={mine.includes(s)} /><span>{t(`nav.${s}`)}</span></label>
                          ))}
                        </div>
                      </fieldset>
                      <SubmitButton className="btn sm">{t("save")}</SubmitButton>
                    </ActionForm>
                  </details>
                )}
              </div>
            );
          })}
        </div>
      </Card>
    </>
  );
}
