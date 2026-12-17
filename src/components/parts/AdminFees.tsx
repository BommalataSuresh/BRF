import { getLocale, getTranslations } from "next-intl/server";
import { Card, Empty, PageHead } from "@/components/ui/Card";
import { ActionForm, SubmitButton } from "@/components/ui/ActionForm";
import { requireAdmin } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { getSetting, type FeeSettings } from "@/lib/data";
import { formatDay, todayStockholm } from "@/lib/time";
import { addFeeRate, recordPayment, saveFeeSettings } from "@/app/(admin)/admin/actions";
import { DeleteButton } from "@/app/(admin)/admin/Delete";

export async function AdminFees({ embed = false }: { embed?: boolean }) {
  const me = await requireAdmin("fees");
  const t = await getTranslations("admin");
  const locale = await getLocale();
  const db = await createClient();
  const isTreasurer = me.role === "treasurer";
  const [{ data: rates }, settings, pay, { data: flats }] = await Promise.all([
    db.from("fee_rates").select("*").order("valid_from", { ascending: false }),
    getSetting<FeeSettings>("fees"),
    isTreasurer ? db.from("payment_records").select("*").order("period", { ascending: false }).order("flat_id").limit(60) : Promise.resolve({ data: [] }),
    db.from("flats").select("id").order("id"),
  ]);
  const month = todayStockholm().slice(0, 7);
  return (
    <>
      {!embed && <PageHead title={t("feesTitle")} sub={t("feesSub")} />}
      <div className="grid2">
        <Card icon="fees" title={t("rates")}>
          <ActionForm action={addFeeRate} resetOnSuccess>
            <label className="f">{t("validFrom")}<input className="t" type="date" name="valid_from" required /></label>
            <label className="f">{t("sekPerSqm")}<input className="t" name="sek_per_sqm" inputMode="decimal" required /></label>
            <label className="f">{t("changePct")}<input className="t" name="change_pct" inputMode="decimal" /></label>
            <label className="f">{t("reason")}<input className="t" name="note" /></label>
            <SubmitButton className="btn">{t("add")}</SubmitButton>
          </ActionForm>
          <div className="list">
            {(rates ?? []).map((r: { id: string; valid_from: string; sek_per_sqm: number; note: string }) => (
              <div className="li" key={r.id}><div className="grow"><b>{formatDay(r.valid_from, locale, { day: "numeric", month: "short", year: "numeric" })} · {r.sek_per_sqm} kr/m²</b><div className="muted">{r.note}</div></div><DeleteButton table="fee_rates" id={r.id} /></div>
            ))}
          </div>
        </Card>
        <Card icon="settings" title={t("paymentDetails")}>
          <ActionForm action={saveFeeSettings}>
            <label className="f">{t("recipient")}<input className="t" name="recipient" defaultValue={settings?.recipient ?? ""} /></label>
            <label className="f">Bankgiro<input className="t" name="bankgiro" defaultValue={settings?.bankgiro ?? ""} /></label>
            <label className="f">{t("treasurerEmail")}<input className="t" type="email" name="treasurer_email" defaultValue={settings?.treasurer_email ?? ""} /></label>
            <label className="check"><input type="checkbox" name="autogiro" defaultChecked={settings?.autogiro ?? true} /><span>Autogiro</span></label>
            <SubmitButton className="btn">{t("save")}</SubmitButton>
          </ActionForm>
        </Card>
        <Card icon="lock" title={t("paymentRecords")} className="span-2" note>
          {!isTreasurer ? <p className="muted" style={{ margin: 0 }}>{t("treasurerOnly")}</p> : (
            <>
              <ActionForm action={recordPayment} resetOnSuccess className="wrap-row">
                <select className="t" name="flat_id" required aria-label={t("flat")}>{(flats ?? []).map(({ id }) => <option key={id} value={id}>{id}</option>)}</select>
                <input className="t" type="month" name="period" defaultValue={month} required aria-label={t("period")} />
                <input className="t" name="amount_sek" inputMode="decimal" placeholder="SEK" required />
                <input className="t" type="date" name="paid_on" aria-label={t("paidOn")} />
                <input className="t" name="note" placeholder={t("note")} />
                <SubmitButton className="btn">{t("record")}</SubmitButton>
              </ActionForm>
              {(pay.data ?? []).length === 0 ? <Empty>{t("none")}</Empty> : (
                <div className="scroll"><table className="tb">
                  <thead><tr><th>{t("period")}</th><th>{t("flat")}</th><th>SEK</th><th>{t("paidOn")}</th><th>{t("note")}</th></tr></thead>
                  <tbody>{(pay.data ?? []).map((p: { id: string; period: string; flat_id: number; amount_sek: number; paid_on: string | null; note: string }) => (
                    <tr key={p.id}><td>{p.period.slice(0, 7)}</td><td>{p.flat_id}</td><td>{p.amount_sek}</td><td>{p.paid_on ?? "–"}</td><td>{p.note}</td></tr>
                  ))}</tbody>
                </table></div>
              )}
            </>
          )}
        </Card>
      </div>
    </>
  );
}
