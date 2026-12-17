import { getTranslations } from "next-intl/server";
import { Card, PageHead } from "@/components/ui/Card";
import { SectionTabs } from "@/components/shell/SectionTabs";
import { ActionForm, SubmitButton } from "@/components/ui/ActionForm";
import { requireActive } from "@/lib/auth";
import { changePassword, updateAccount } from "@/app/(app)/settings/actions";

export async function SettingsAccount({ embed = false }: { embed?: boolean }) {
  const p = await requireActive();
  const t = await getTranslations("settings");
  const tr = await getTranslations("roles");
  return (
    <>
      {!embed && <PageHead title={t("accountTitle")} sub={t("accountSub")} />}
      {!embed && <SectionTabs />}
      <div className="grid2">
        <Card icon="user" title={t("profile")}>
          <ActionForm action={updateAccount}>
            <label className="f">{t("fullName")}<input className="t" name="full_name" defaultValue={p.full_name} required minLength={2} autoComplete="name" /></label>
            <label className="f">{t("email")}<input className="t" value={p.email} disabled readOnly /></label>
            <label className="f">{p.role === "admin" ? t("adminMobile") : t("phone")}<input className="t" type="tel" name="phone" defaultValue={p.phone ?? ""} autoComplete="tel" maxLength={26} required={p.role === "admin"} />
              {p.role === "admin" && <span className="muted">{t("adminContactHint")}</span>}
            </label>
            <label className="f">{t("flat")}<input className="t" value={`${p.flat_id ?? "–"} · ${tr(p.role)}`} disabled readOnly /></label>
            <label className="check"><input type="checkbox" name="show_in_directory" defaultChecked={p.show_in_directory} /><span>{t("showInDirectory")}</span></label>
            <SubmitButton className="btn">{t("save")}</SubmitButton>
          </ActionForm>
        </Card>
        <Card icon="lock" title={t("passwordTitle")}>
          <ActionForm action={changePassword} resetOnSuccess>
            <label className="f">{t("newPassword")}<input className="t" type="password" name="password" minLength={8} required autoComplete="new-password" /></label>
            <SubmitButton className="btn">{t("changePassword")}</SubmitButton>
          </ActionForm>
          <p className="muted" style={{ margin: 0 }}>{t("flatChangeNote")}</p>
          <form action="/auth/signout" method="post"><button className="btn s" type="submit">{t("signOut")}</button></form>
        </Card>
      </div>
    </>
  );
}
