import Link from "next/link";
import { getLocale, getTranslations } from "next-intl/server";
import { Card } from "@/components/ui/Card";
import { HeroArt } from "@/components/HeroArt";
import { Icon } from "@/components/Icon";
import { requireActive } from "@/lib/auth";
import { pick } from "@/lib/content";
import { createClient } from "@/lib/supabase/server";
import { getSetting, getSlots, slotLabel, type BuildingSettings } from "@/lib/data";
import { formatDateTime, formatDay, minutesNowStockholm, todayStockholm } from "@/lib/time";
import type { Booking, ChatMessage, ChatRoom, Machine, Meeting, Notice } from "@/lib/types";

/** Home: a greeting, the next laundry time and a short "For you" list. */
export default async function HomePage() {
  const profile = await requireActive();
  const supabase = await createClient();
  const locale = await getLocale();
  const t = await getTranslations("home");
  const today = todayStockholm();
  const slots = await getSlots();

  const [bookingsRes, noticeRes, meetingRes, machinesRes, roomRes, building] = await Promise.all([
    supabase.from("bookings").select("*").eq("status", "active").gte("date", today).order("date").order("slot_id").limit(3),
    supabase.from("notices").select("*").eq("important", true).order("pinned", { ascending: false }).order("published_at", { ascending: false }).limit(1),
    supabase.from("meetings").select("*, meeting_rsvps(answer)").gte("starts_at", new Date().toISOString()).order("starts_at").limit(1),
    supabase.from("laundry_machines").select("*").order("sort"),
    supabase.from("chat_rooms").select("*, chat_messages(body, sender_flat, created_at, hidden)").eq("is_public", false).order("last_message_at", { ascending: false }).limit(1),
    getSetting<BuildingSettings>("building"),
  ]);

  const bookings = (bookingsRes.data ?? []) as Booking[];
  const nowMin = minutesNowStockholm();
  const next = bookings.find((b) => b.date > today || Number(slots.find((s) => s.id === b.slot_id)?.end_time.slice(0, 2)) * 60 > nowMin);
  const nextSlot = next ? slots.find((s) => s.id === next.slot_id) : undefined;
  const isToday = next?.date === today;
  const notice = (noticeRes.data?.[0] ?? null) as Notice | null;
  const meeting = (meetingRes.data?.[0] ?? null) as (Meeting & { meeting_rsvps: { answer: string }[] }) | null;
  const broken = ((machinesRes.data ?? []) as Machine[]).filter((m) => m.status !== "ok");
  const room = roomRes.data?.[0] as (ChatRoom & { chat_messages: ChatMessage[] }) | undefined;
  const lastMsg = [...(room?.chat_messages ?? [])].sort((a, b) => b.created_at.localeCompare(a.created_at))[0];
  const weekAgo = Date.now() - 7 * 86_400_000;
  const newMsg = room && lastMsg && !lastMsg.hidden && lastMsg.sender_flat !== profile.flat_id && new Date(lastMsg.created_at).getTime() > weekAgo ? lastMsg : null;

  const hour = Number(new Intl.DateTimeFormat("en-GB", { hour: "2-digit", hourCycle: "h23", timeZone: "Europe/Stockholm" }).format(new Date()));
  const greeting = hour < 5 ? t("greetingEvening") : hour < 10 ? t("greetingMorning") : hour < 18 ? t("greetingDay") : t("greetingEvening");
  const firstName = profile.full_name.split(" ")[0];

  const row = (icon: string, title: string, sub: string, label: string, href: string) => (
    <div className="li" key={href + title}>
      <span className="ch"><span className="ic"><Icon name={icon} size={17} /></span></span>
      <div className="grow"><b>{title}</b><div className="muted" style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{sub}</div></div>
      <Link className="link" href={href}>{label}</Link>
    </div>
  );
  const rows = [
    notice && row("megaphone", pick(locale, notice.title, notice.title_sv), t("importantNotice", { date: formatDateTime(notice.published_at, locale, { day: "numeric", month: "short" }) }), t("read"), "/community"),
    meeting && !meeting.meeting_rsvps?.[0] && row("calendar", `${pick(locale, meeting.title, meeting.title_sv)}, ${formatDateTime(meeting.starts_at, locale, { day: "numeric", month: "long" })}`, t("notAnswered"), t("reply"), "/community"),
    newMsg && row("messages", t("newMessageFrom", { who: newMsg.sender_flat ? t("flat", { flat: newMsg.sender_flat }) : t("theBoard") }), newMsg.body, t("open"), `/messages?dm=${room!.id}`),
  ].filter(Boolean);

  return (
    <>
      <section className="welcome">
        <div className="w-txt">
          <div className="muted">
            {formatDay(today, locale, { weekday: "long", day: "numeric", month: "long" })} · {building?.name ?? "Resident Hub"} · {t("flat", { flat: profile.flat_id ?? "–" })}
          </div>
          <h1>{greeting}, {firstName}</h1>
          <div>{t("tagline")}</div>
        </div>
        <HeroArt flat={profile.flat_id} label={t("heroLabel", { flat: profile.flat_id ?? "" })} />
      </section>
      <section className="card">
        <div className="muted">{t("nextLaundry")}</div>
        {next && nextSlot ? (
          <div className="big">{isToday ? t("today") : formatDay(next.date, locale)} · {slotLabel(nextSlot)}</div>
        ) : (
          <div className="big">{t("nothingBooked")}</div>
        )}
        {broken.length > 0 && <div className="muted">{t("outOfOrder", { names: broken.map((m) => m.name).join(", ") })}</div>}
        <div className="wrap-row">
          {next ? (
            <>
              <Link className="btn" href="/laundry/bookings">{isToday ? t("checkInOrCancel") : t("viewBooking")}</Link>
              <Link className="btn s" href="/laundry/book">{t("bookAnother")}</Link>
            </>
          ) : (
            <Link className="btn" href="/laundry/book">{t("bookTime")}</Link>
          )}
        </div>
      </section>
      <Card title={t("forYou")}>
        <div className="list">
          {rows.length > 0 ? rows : <div className="li muted">{t("nothingForYou")}</div>}
        </div>
      </Card>
    </>
  );
}
