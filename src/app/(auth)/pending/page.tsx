import { redirect } from "next/navigation";
import { getTranslations } from "next-intl/server";
import { ActionForm, SubmitButton } from "@/components/ui/ActionForm";
import { createClient } from "@/lib/supabase/server";
import { claimBrfAdmin } from "../actions";
import { getProfile } from "@/lib/auth";

export const metadata = { title: "Waiting for approval" };

export default async function PendingPage() {
  const profile = await getProfile();
  if (!profile) redirect("/login");
  if (profile.status === "active") redirect("/");
  const t = await getTranslations("auth");
  const supabase = await createClient();
  const { data: invited } = await supabase.rpc("has_brf_admin_invite");
  const inactive = profile.status === "inactive";
  return (
    <>
      {invited ? (
        <>
          <h1 style={{ fontSize: 24 }}>{t("activateAdmin")}</h1>
          <p>{t("adminContactHint", { email: profile.email })}</p>
          <ActionForm action={claimBrfAdmin}>
            <label className="f">{t("mobileRequired")}
              <input className="t" name="phone" type="tel" autoComplete="tel" defaultValue={profile.phone ?? ""} required maxLength={26} />
            </label>
            <SubmitButton className="btn full">{t("activateAdmin")}</SubmitButton>
          </ActionForm>
        </>
      ) : (
        <>
          <h1 style={{ fontSize: 24 }}>{inactive ? t("inactiveTitle") : t("pendingTitle")}</h1>
          <p>{inactive ? t("inactiveBody") : t("pendingBody", { name: profile.full_name.split(" ")[0], flat: profile.flat_id ?? "–" })}</p>
        </>
      )}
      <form action="/auth/signout" method="post">
        <button className="btn s full" type="submit">{t("signOut")}</button>
      </form>
    </>
  );
}
