import Link from "next/link";
import Script from "next/script";
import { getTranslations } from "next-intl/server";
import { ActionForm, SubmitButton } from "@/components/ui/ActionForm";
import { signUp } from "../actions";
import { env } from "@/lib/env";
import { SetupNotice } from "@/components/SetupNotice";

export const metadata = { title: "Create account" };

export default async function SignupPage({ searchParams }: { searchParams: Promise<{ brf?: string }> }) {
  if (!env.isConfigured()) return <SetupNotice />;
  const t = await getTranslations("auth");
  const siteKey = process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY;
  const { brf } = await searchParams;
  return (
    <>
      <div>
        <h1 style={{ fontSize: 24 }}>{t("signupTitle")}</h1>
        <p className="sub-h">{t("signupSub")}</p>
      </div>
      <ActionForm action={signUp} resetOnSuccess>
        <label className="f">
          {t("fullName")}
          <input className="t" name="full_name" autoComplete="name" required minLength={2} />
        </label>
        <label className="f">
          {t("associationCode")}
          <input className="t" name="brf" defaultValue={brf ?? ""} autoCapitalize="none" required maxLength={63} />
        </label>
        <label className="f">
          {t("flat")}
          <input className="t" name="flat_id" type="number" min={1} max={32767} step={1} aria-describedby="flat-hint" />
          <span id="flat-hint" className="muted">{t("signupFlatHint")}</span>
        </label>
        <label className="f">
          {t("email")}
          <input className="t" type="email" name="email" autoComplete="email" required />
        </label>
        <label className="f">
          {t("password")}
          <input className="t" type="password" name="password" autoComplete="new-password" required minLength={8} aria-describedby="pw-hint" />
          <span id="pw-hint" className="muted" style={{ fontWeight: 400 }}>{t("passwordHint")}</span>
        </label>
        <label className="f">
          {t("mobile")}
          <input className="t" name="phone" type="tel" autoComplete="tel" maxLength={26} />
        </label>
        <label className="check">
          <input type="checkbox" name="privacy" required />
          <span>
            {t("acceptPrivacy")} <Link href="/privacy" className="link" target="_blank">{t("privacy")}</Link>
          </span>
        </label>
        {siteKey && (
          <>
            <Script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer />
            <div className="cf-turnstile" data-sitekey={siteKey} />
          </>
        )}
        <SubmitButton className="btn full">{t("createAccount")}</SubmitButton>
        <p className="muted">{t("approvalNote")}</p>
      </ActionForm>
      <p className="muted">
        {t("haveAccount")} <Link href="/login" className="link">{t("login")}</Link>
      </p>
    </>
  );
}
