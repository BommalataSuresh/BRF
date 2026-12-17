import Link from "next/link";
import { getLocale, getTranslations } from "next-intl/server";
import { Markdown } from "@/components/ui/Markdown";
import { getProfile } from "@/lib/auth";
import { env } from "@/lib/env";
import { createClient } from "@/lib/supabase/server";

export const metadata = { title: "Privacy policy" };

export default async function PrivacyPage() {
  const t = await getTranslations("auth");
  const locale = await getLocale();
  const profile = env.isConfigured() ? await getProfile() : null;
  let policy = null;

  if (profile) {
    const db = await createClient();
    const { data } = await db.from("info_pages")
      .select("title_en, title_sv, body_en, body_sv").eq("slug", "privacy").maybeSingle();
    policy = data;
  }

  return (
    <main className="auth-wrap">
      <div className="auth-card" style={{ maxWidth: 640 }}>
        <h1 style={{ fontSize: 24 }}>{policy ? (locale === "sv" ? policy.title_sv : policy.title_en) : t("privacy")}</h1>
        {policy ? (
          <Markdown text={locale === "sv" ? policy.body_sv : policy.body_en} />
        ) : (
          <>
            <p>{t("privacyData")}</p>
            <p>{t("privacyAdmins")}</p>
            <p>{t("privacyContact")}</p>
          </>
        )}
        <Link href="/login" className="link">← {t("login")}</Link>
      </div>
    </main>
  );
}
