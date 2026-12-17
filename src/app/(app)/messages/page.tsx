import Link from "next/link";
import { getLocale, getTranslations } from "next-intl/server";
import { Lock, Pin, PinOff, Plus, Users } from "lucide-react";
import { PageHead } from "@/components/ui/Card";
import { ActionForm, SubmitButton } from "@/components/ui/ActionForm";
import { getAdminSections, requireActive } from "@/lib/auth";
import { CHANNELS, TOPICS } from "@/lib/chat";
import { createClient } from "@/lib/supabase/server";
import { formatDateTime } from "@/lib/time";
import type { ChatMessage, ChatRoom } from "@/lib/types";
import { pinMessage, reportRoom, setRoomStatus, startChat } from "./actions";
import { ChatComposer } from "./ChatComposer";
import { MessageMenu } from "./MessageMenu";
import { RoomLive } from "./RoomLive";

export const metadata = { title: "Chat room" };

const FEED_ID = "chatbox";
const GROUP_MS = 5 * 60 * 1000;
const EDIT_MS = 15 * 60 * 1000;
const UUID = /^[0-9a-f-]{36}$/i;

type Search = { c?: string; dm?: string; new?: string; panel?: string; flat?: string; topic?: string };

/**
 * Chat room: topic channels everyone can read and write in, plus private direct messages.
 * Flats are shown by number, never by name. Only admins pin messages.
 */
export default async function ChatRoomPage({ searchParams }: { searchParams: Promise<Search> }) {
  const sp = await searchParams;
  const profile = await requireActive();
  const t = await getTranslations("messages");
  const locale = await getLocale();
  const supabase = await createClient();
  const canPin = (await getAdminSections()).includes("messages");
  const isBoard = ["board", "treasurer", "admin"].includes(profile.role);

  const [{ data: roomRows }, { data: dmRows }, { data: memberRows }, { data: flats }] = await Promise.all([
    supabase.from("chat_rooms").select("*").eq("is_public", true),
    supabase.from("chat_rooms").select("*").eq("is_public", false).order("last_message_at", { ascending: false }).limit(60),
    supabase.rpc("chat_members"),
    supabase.from("flats").select("id").order("id"),
  ]);
  const channelRooms = (roomRows ?? []) as ChatRoom[];
  const channels = CHANNELS.map((slug) => channelRooms.find((r) => r.channel === slug)).filter((r): r is ChatRoom => !!r);
  const dms = (dmRows ?? []) as ChatRoom[];
  const members = (memberRows ?? []) as { flat_id: number; is_admin: boolean }[];
  const adminFlats = new Set(members.filter((m) => m.is_admin).map((m) => m.flat_id));

  const dm = sp.dm && UUID.test(sp.dm) ? dms.find((r) => r.id === sp.dm) : undefined;
  const creating = sp.new === "1" && !!profile.flat_id;
  const channel = dm || creating ? undefined : channels.find((r) => r.channel === sp.c) ?? channels[0];
  const room = dm ?? channel;
  const panel = channel && (sp.panel === "pins" || sp.panel === "members") ? sp.panel : null;

  const { data: rows } = room
    ? await supabase.from("chat_messages").select("*").eq("room_id", room.id).order("created_at", { ascending: false }).limit(200)
    : { data: [] };
  if (room) {
    const url = dm ? `/messages?dm=${room.id}` : `/messages?c=${channel?.channel}`;
    await supabase.from("notifications").update({ read_at: new Date().toISOString() }).eq("user_id", profile.id).eq("url", url).is("read_at", null);
  }
  const messages = ((rows ?? []) as ChatMessage[]).reverse();
  const pins = messages.filter((m) => m.pinned && !m.hidden && !m.deleted_at).sort((a, b) => (a.pinned_at ?? "").localeCompare(b.pinned_at ?? ""));
  const lastPin = pins[pins.length - 1];

  const nowMs = Date.now();
  const dayKey = (iso: string) => formatDateTime(iso, "en", { year: "numeric", month: "2-digit", day: "2-digit" });
  const today = dayKey(new Date().toISOString());
  const yesterday = dayKey(new Date(Date.now() - 86_400_000).toISOString());
  const dayLabel = (iso: string) => {
    const k = dayKey(iso);
    if (k === today) return t("today");
    if (k === yesterday) return t("yesterday");
    return formatDateTime(iso, locale, { weekday: "long", day: "numeric", month: "long" });
  };
  const timeOf = (iso: string) => formatDateTime(iso, locale, { hour: "2-digit", minute: "2-digit" });

  const who = (flat: number | null) => (flat ? t("flat", { flat }) : t("board"));
  const avatar = (flat: number | null) => (
    <span className={`flat${flat === null || adminFlats.has(flat) ? " adm" : ""}`}>{flat ?? "BRF"}</span>
  );
  const author = (m: ChatMessage) => (
    <>
      {who(m.sender_flat)}
      {m.sender_id === profile.id && ` (${t("you")})`}
      {m.sender_flat !== null && adminFlats.has(m.sender_flat) && <span className="tag">{t("adminTag")}</span>}
    </>
  );

  /** Name of a direct message as seen by the current reader. */
  const dmName = (r: ChatRoom) => {
    const others = r.flat_ids.filter((f) => f !== profile.flat_id).map((f) => t("flat", { flat: f }));
    const board = r.includes_board && r.flat_ids.includes(profile.flat_id ?? -1) ? [t("board")] : [];
    return [...others, ...board].join(", ") || t("board");
  };

  const href = (q: Record<string, string | undefined>) => {
    const u = new URLSearchParams();
    for (const [k, v] of Object.entries(q)) if (v) u.set(k, v);
    const s = u.toString();
    return s ? `/messages?${s}` : "/messages";
  };

  const feed = (list: ChatMessage[], pinnable: boolean) =>
    list.map((m, i) => {
      const prev = list[i - 1];
      const newDay = !prev || dayKey(prev.created_at) !== dayKey(m.created_at);
      const first =
        newDay || m.pinned || prev.pinned || prev.sender_flat !== m.sender_flat || prev.sender_id !== m.sender_id ||
        new Date(m.created_at).getTime() - new Date(prev.created_at).getTime() >= GROUP_MS;
      return (
        <div key={m.id}>
          {newDay && <div className="day-sep" role="separator">{dayLabel(m.created_at)}</div>}
          <article id={`m-${m.id}`} className={`msg${first ? " first" : ""}${m.pinned ? " pinned" : ""}`}>
            <div>{first && avatar(m.sender_flat)}</div>
            <div>
              {m.pinned && <div className="pinned-label"><Pin size={12} aria-hidden />{t("pinned")}</div>}
              {first && <div className="who">{author(m)}<time dateTime={m.created_at}>{timeOf(m.created_at)}</time></div>}
              {m.deleted_at ? <p className="gone">{t("deletedMsg")}</p> : <p>{m.hidden ? <i>{t("removed")}</i> : m.body}{m.edited_at && <span className="edited">({t("edited")})</span>}</p>}
            </div>
            <div style={{ display: "flex", gap: 2, alignItems: "center" }}>
              {!m.deleted_at && !m.hidden && (m.sender_id === profile.id || canPin) && (
                <MessageMenu
                  id={m.id}
                  body={m.body}
                  canEdit={m.sender_id === profile.id && nowMs - new Date(m.created_at).getTime() < EDIT_MS}
                  canDelete
                />
              )}
              {pinnable && !m.hidden && !m.deleted_at && (
                <ActionForm action={pinMessage} className="inline-form">
                  <input type="hidden" name="id" value={m.id} />
                  <input type="hidden" name="pin" value={m.pinned ? "0" : "1"} />
                  <button type="submit" className="pinbtn" aria-label={`${m.pinned ? t("unpin") : t("pin")} – ${who(m.sender_flat)}`}>
                    {m.pinned ? <PinOff size={14} aria-hidden /> : <Pin size={14} aria-hidden />}
                    <span className="lbl">{m.pinned ? t("unpin") : t("pin")}</span>
                  </button>
                </ActionForm>
              )}
            </div>
          </article>
        </div>
      );
    });

  const railItem = (to: string, label: string, on: boolean) => (
    <Link key={to} href={to} className={`ch-btn${on ? " on" : ""}`} aria-current={on ? "page" : undefined} scroll={false}>{label}</Link>
  );

  const presetFlat = Number(sp.flat);
  const presetTopic = sp.topic && (TOPICS as readonly string[]).includes(sp.topic) ? sp.topic : "other";
  // A board member answering a direct message to the board writes as "The board".
  const boardViewer = !!dm && isBoard && dm.includes_board && !dm.flat_ids.includes(profile.flat_id ?? -1);

  return (
    <>
      <PageHead title={t("title")} sub={t("sub")} />
      <div className={`room${panel ? " side-open" : ""}`}>
        <nav className="rail" aria-label={t("railLabel")}>
          <h4>{t("channels")}</h4>
          {channels.map((r) => railItem(href({ c: r.channel ?? undefined }), `# ${r.channel}`, !!channel && channel.id === r.id))}
          <h4>
            {t("directMessages")}
            {profile.flat_id && (
              <Link href={href({ new: "1" })} aria-label={t("newDm")} style={{ display: "flex", padding: 2 }}><Plus size={14} aria-hidden /></Link>
            )}
          </h4>
          {dms.map((r) => railItem(href({ dm: r.id }), dmName(r), dm?.id === r.id))}
        </nav>

        {creating ? (
          <section className="pane">
            <div className="feed" style={{ display: "block", padding: 16 }}>
              <h2 style={{ marginBottom: 12 }}>{t("newTitle")}</h2>
              <ActionForm action={startChat}>
                <div className="grid2">
                  <label className="f">
                    {t("to")}
                    <select className="t" name="to" required defaultValue={presetFlat ? String(presetFlat) : "board"}>
                      <option value="board">{t("board")}</option>
                      {(flats ?? []).filter(({ id }) => id !== profile.flat_id).map(({ id }) => (
                        <option key={id} value={id}>{t("flat", { flat: id })}</option>
                      ))}
                    </select>
                  </label>
                  <label className="f">
                    {t("topic")}
                    <select className="t" name="topic" required defaultValue={presetTopic}>
                      {TOPICS.map((x) => <option key={x} value={x}>{t(`topics.${x}`)}</option>)}
                    </select>
                  </label>
                </div>
                <label className="f">
                  {t("message")}
                  <textarea className="t" name="body" required maxLength={2000} placeholder={t("messagePlaceholder")} />
                </label>
                <div className="row" style={{ justifyContent: "flex-start", gap: 8 }}>
                  <SubmitButton className="btn">{t("sendMessage")}</SubmitButton>
                  <Link className="btn s" href="/messages">{t("cancel")}</Link>
                </div>
              </ActionForm>
              <p className="muted"><Lock size={12} aria-hidden /> {t("privacyNote")}</p>
            </div>
          </section>
        ) : room ? (
          <section className="pane">
            {dm ? (
              <header className="room-head">
                <div className="grow">
                  <h3>{dmName(dm)}</h3>
                  <div className="muted">{t("privateTopic", { topic: t(`topics.${dm.topic}`) })}</div>
                </div>
                {dm.status === "open" ? (
                  <ActionForm action={setRoomStatus} className="inline-form">
                    <input type="hidden" name="room_id" value={dm.id} />
                    <input type="hidden" name="status" value="resolved" />
                    <SubmitButton className="btn s sm">{t("markResolved")}</SubmitButton>
                  </ActionForm>
                ) : (
                  <span className="chip good">{t("resolved")}</span>
                )}
              </header>
            ) : (
              <header className="room-head">
                <div className="grow">
                  <h3># {channel!.channel}</h3>
                  <div className="muted">{t(`channelTopics.${channel!.channel}`)}</div>
                </div>
                <Link scroll={false} className={`tool${panel === "pins" ? " on" : ""}`} href={href({ c: channel!.channel ?? undefined, panel: panel === "pins" ? undefined : "pins" })} aria-label={`${t("pinnedMessages")}, ${pins.length}`}>
                  <Pin size={16} aria-hidden /><span className="lbl">{t("pinnedMessages")}</span> {pins.length}
                </Link>
                <Link scroll={false} className={`tool${panel === "members" ? " on" : ""}`} href={href({ c: channel!.channel ?? undefined, panel: panel === "members" ? undefined : "members" })} aria-label={t("members")}>
                  <Users size={16} aria-hidden /><span className="lbl">{t("members")}</span>
                </Link>
              </header>
            )}
            {lastPin && channel && (
              <a className="pinbar" href={`#m-${lastPin.id}`}>
                <Pin size={14} aria-hidden /><span><b>{who(lastPin.sender_flat)}:</b> {lastPin.body}</span>
              </a>
            )}
            <div id={FEED_ID} className="feed" role="log" aria-live="polite" aria-label={t("chatLabel")}>
              <div>
                {messages.length === 0 ? <p className="muted" style={{ padding: 14 }}>{t("noMessages")}</p> : feed(messages, !!channel && canPin)}
              </div>
            </div>
            <RoomLive roomId={room.id} feedId={FEED_ID} />
            <ChatComposer
              roomId={room.id}
              asBoard={boardViewer}
              placeholder={dm ? t("messageTo", { name: dmName(dm) }) : t("messageChannel", { channel: channel!.channel ?? "" })}
            />
            {dm ? (
              <div className="room-note">
                <Lock size={12} aria-hidden style={{ verticalAlign: "-2px" }} />{" "}
                {boardViewer ? t("dmBoardNote") : t("dmNote", { who: dm.includes_board ? t("theBoard") : dmName(dm) })}
                {!boardViewer && !dm.includes_board && (
                  dm.reported ? (
                    <> {t("reported")}</>
                  ) : (
                    <ActionForm action={reportRoom} className="inline-form">
                      <input type="hidden" name="room_id" value={dm.id} />
                      <SubmitButton className="link">{t("reportToBoard")}</SubmitButton>
                    </ActionForm>
                  )
                )}
              </div>
            ) : (
              <div className="room-note">{t("channelNote")}</div>
            )}
          </section>
        ) : (
          <section className="pane"><div className="feed"><p className="muted" style={{ padding: 14 }}>{t("noChannels")}</p></div></section>
        )}

        {panel === "pins" && channel && (
          <aside className="panel" aria-label={t("pinnedMessages")}>
            <div className="row"><h3>{t("pinnedMessages")}</h3><Link className="link" scroll={false} href={href({ c: channel.channel ?? undefined })}>{t("close")}</Link></div>
            {pins.length === 0 ? (
              <div className="muted">{t("nothingPinned")}{canPin ? ` ${t("usePin")}` : ""}</div>
            ) : (
              pins.map((p) => (
                <div className="pin-card" key={p.id}>
                  <b>{who(p.sender_flat)}</b>
                  <div>{p.body}</div>
                  <div className="row" style={{ justifyContent: "flex-start" }}>
                    <a className="link" href={`#m-${p.id}`}>{t("jump")}</a>
                    {canPin && (
                      <ActionForm action={pinMessage} className="inline-form">
                        <input type="hidden" name="id" value={p.id} />
                        <input type="hidden" name="pin" value="0" />
                        <SubmitButton className="link">{t("unpin")}</SubmitButton>
                      </ActionForm>
                    )}
                  </div>
                </div>
              ))
            )}
          </aside>
        )}
        {panel === "members" && channel && (
          <aside className="panel" aria-label={t("members")}>
            <div className="row"><h3>{t("members")}</h3><Link className="link" scroll={false} href={href({ c: channel.channel ?? undefined })}>{t("close")}</Link></div>
            {([[t("admins"), members.filter((m) => m.is_admin)], [t("residents"), members.filter((m) => !m.is_admin)]] as const).map(([title, list]) => (
              <div key={title} style={{ display: "grid", gap: 8 }}>
                <div className="muted"><b>{title} · {list.length}</b></div>
                {list.map((m) => (
                  <div className="member" key={m.flat_id}>{avatar(m.flat_id)}<span>{t("flat", { flat: m.flat_id })}</span></div>
                ))}
              </div>
            ))}
          </aside>
        )}
      </div>
    </>
  );
}
