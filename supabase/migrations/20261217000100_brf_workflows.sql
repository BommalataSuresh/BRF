-- Scope security-definer workflows explicitly. Table policies also protect direct API access.

create or replace function public.setting(p_key text)
returns jsonb language sql stable security definer set search_path = public as $$
  select value from public.app_settings where brf_id = public.my_brf() and key = p_key;
$$;

create or replace function public.slot_start(p_date date, p_slot smallint)
returns timestamptz language sql stable security definer set search_path = public as $$
  select (p_date + start_time) at time zone 'Europe/Stockholm' from public.time_slots where brf_id = public.my_brf() and id = p_slot;
$$;

create or replace function public.slot_end(p_date date, p_slot smallint)
returns timestamptz language sql stable security definer set search_path = public as $$
  select (p_date + end_time) at time zone 'Europe/Stockholm' from public.time_slots where brf_id = public.my_brf() and id = p_slot;
$$;

create or replace function public.enqueue_notification(
  p_users uuid[], p_kind text,
  p_title_en text, p_title_sv text, p_body_en text, p_body_sv text,
  p_url text, p_email boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare
  r record;
  v_id uuid;
  v_cat boolean;
begin
  for r in
    select p.id, p.brf_id, coalesce(np.push_enabled, true) as push_on, coalesce(np.email_enabled, true) as email_on,
           case p_kind
             when 'notice' then coalesce(np.notices, true)
             when 'meeting' then coalesce(np.meetings, true)
             when 'laundry' then coalesce(np.laundry, true)
             when 'reminder' then coalesce(np.laundry, true)
             when 'machine' then coalesce(np.laundry, true)
             when 'chat' then case when p_url like '/messages?c=%' then coalesce(np.chat_public, true) else coalesce(np.chat, true) end
             else true end as cat_on
    from public.profiles p
    left join public.notification_preferences np on np.user_id = p.id
    where p.id = any (p_users) and p.status = 'active'
  loop
    insert into public.notifications (brf_id, user_id, kind, title_en, title_sv, body_en, body_sv, url)
    values (r.brf_id, r.id, p_kind, p_title_en, p_title_sv, coalesce(p_body_en, ''), coalesce(p_body_sv, ''), coalesce(p_url, '/'))
    returning id into v_id;
    v_cat := r.cat_on;
    if v_cat and r.push_on then
      insert into public.notification_deliveries (brf_id, notification_id, channel) values (r.brf_id, v_id, 'push');
    end if;
    if v_cat and p_email and r.email_on then
      insert into public.notification_deliveries (brf_id, notification_id, channel) values (r.brf_id, v_id, 'email');
    end if;
  end loop;
end;
$$;

create or replace function public.active_user_ids()
returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(id), '{}') from public.profiles where status = 'active' and brf_id = public.my_brf();
$$;

revoke execute on function public.active_user_ids() from public, anon, authenticated;

create or replace function public.flat_user_ids(p_flats smallint[])
returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(id), '{}') from public.profiles where status = 'active' and brf_id = public.my_brf() and flat_id = any (p_flats);
$$;

revoke execute on function public.flat_user_ids(smallint[]) from public, anon, authenticated;

create or replace function public.admin_user_ids(p_section text)
returns uuid[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct p.id), '{}') from public.profiles p
  left join public.admin_permissions a on a.user_id = p.id and a.section = p_section
  where p.status = 'active' and p.brf_id = public.my_brf() and (p.role = 'admin' or (p.role in ('board', 'treasurer') and a.user_id is not null));
$$;

revoke execute on function public.admin_user_ids(text) from public, anon, authenticated;

create or replace function public.on_notice_published()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform public.enqueue_notification(array(select id from public.profiles where brf_id = new.brf_id and status = 'active'), 'notice',
    case when new.important then 'Important notice' else 'New notice' end,
    case when new.important then 'Viktigt anslag' else 'Nytt anslag' end,
    new.title, coalesce(nullif(new.title_sv, ''), new.title), '/community', new.important);
  return new;
end;
$$;

create or replace function public.on_meeting_created()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_when text := to_char(new.starts_at at time zone 'Europe/Stockholm', 'YYYY-MM-DD HH24:MI') || ' · ' || new.location;
begin
  perform public.enqueue_notification(array(select id from public.profiles where brf_id = new.brf_id and status = 'active'), 'meeting',
    'New meeting: ' || new.title, 'Nytt möte: ' || coalesce(nullif(new.title_sv, ''), new.title),
    v_when, v_when, '/community/meetings');
  return new;
end;
$$;

create or replace function public.on_meeting_changed()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_when text := to_char(new.starts_at at time zone 'Europe/Stockholm', 'YYYY-MM-DD HH24:MI') || ' · ' || new.location;
begin
  if new.starts_at is distinct from old.starts_at or new.location is distinct from old.location then
    perform public.enqueue_notification(array(select id from public.profiles where brf_id = new.brf_id and status = 'active'), 'meeting',
      'Meeting changed: ' || new.title, 'Mötet har ändrats: ' || coalesce(nullif(new.title_sv, ''), new.title),
      v_when, v_when, '/community/meetings');
  end if;
  return new;
end;
$$;

create or replace function public.on_chat_message()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_room public.chat_rooms;
  v_users uuid[];
  v_from text;
  v_url text;
  v_label text;
begin
  update public.chat_rooms set last_message_at = new.created_at, status = 'open' where brf_id = new.brf_id and id = new.room_id returning * into v_room;
  v_from := coalesce('Flat ' || new.sender_flat::text, 'The board');
  if v_room.is_public then
    v_url := '/messages?c=' || v_room.channel;
    v_label := replace(v_room.channel, '-', ' ');
    v_users := array(
      select p.id from public.profiles p
      where p.brf_id = new.brf_id and p.status = 'active' and p.id is distinct from new.sender_id
        and not exists (select 1 from public.notifications n where n.user_id = p.id and n.url = v_url and n.read_at is null));
    perform public.enqueue_notification(v_users, 'chat',
      'Chat room · ' || v_label, 'Chattrum · ' || v_label,
      v_from || ': ' || left(new.body, 120), coalesce('Lägenhet ' || new.sender_flat::text, 'Styrelsen') || ': ' || left(new.body, 120), v_url);
    return new;
  end if;
  v_users := array(
    select p.id from public.profiles p
    where p.brf_id = new.brf_id and p.status = 'active' and p.id is distinct from new.sender_id
      and (p.flat_id = any (v_room.flat_ids) and p.flat_id is distinct from new.sender_flat
           or (v_room.includes_board and p.role in ('board', 'treasurer', 'admin') and new.sender_flat is not null)));
  perform public.enqueue_notification(v_users, 'chat',
    v_from, coalesce('Lägenhet ' || new.sender_flat::text, 'Styrelsen'),
    left(new.body, 140), left(new.body, 140), '/messages?dm=' || new.room_id::text);
  return new;
end;
$$;

create or replace function public.on_machine_report()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_name text;
begin
  update public.laundry_machines set status = 'out_of_order', note = left(new.description, 200), updated_at = now()
  where brf_id = new.brf_id and id = new.machine_id returning name into v_name;
  perform public.enqueue_notification(array(select p.id from public.profiles p
      where p.brf_id = new.brf_id and p.status = 'active'
        and (p.role = 'admin' or (p.role in ('board', 'treasurer') and exists (
          select 1 from public.admin_permissions a where a.user_id = p.id and a.section = 'machines')))), 'machine',
    'Machine reported: ' || v_name, 'Felanmälan: ' || v_name,
    coalesce('Flat ' || new.flat_id::text || ': ', '') || left(new.description, 140),
    coalesce('Lägenhet ' || new.flat_id::text || ': ', '') || left(new.description, 140),
    '/admin/machines');
  return new;
end;
$$;

create or replace function public.slot_availability(p_from date, p_to date)
returns table (day date, slot_id smallint, state text, booking_id uuid, booking_code text)
language sql stable security definer set search_path = public as $$
  with days as (
    select d::date as day from generate_series(p_from, least(p_to, p_from + 62), interval '1 day') d
  )
  select d.day, s.id,
    case
      when exists (select 1 from public.maintenance_blocks m where m.brf_id = s.brf_id and m.date = d.day and (m.slot_id is null or m.slot_id = s.id)) then 'closed'
      when b.flat_id = public.my_flat() then 'yours'
      when public.slot_end(d.day, s.id) <= now() then 'past'
      when b.id is not null then 'taken'
      else 'free'
    end,
    case when b.flat_id = public.my_flat() then b.id end,
    case when b.flat_id = public.my_flat() then b.code end
  from days d
  cross join public.time_slots s
  left join public.bookings b on b.brf_id = s.brf_id and b.date = d.day and b.slot_id = s.id and b.status in ('active', 'completed')
  where s.brf_id = public.my_brf() and public.is_active()
  order by d.day, s.id;
$$;

create or replace function public.book_slot(p_date date, p_slot smallint)
returns public.bookings language plpgsql security definer set search_path = public as $$
declare
  v_me public.profiles;
  v_rules jsonb := coalesce(public.setting('laundry'), '{}'::jsonb);
  v_days_ahead int := coalesce((v_rules ->> 'days_ahead')::int, 30);
  v_per_week int := coalesce((v_rules ->> 'per_week')::int, 3);
  v_week_start date := date_trunc('week', p_date)::date;
  v_row public.bookings;
  v_slot public.time_slots;
begin
  select * into v_me from public.profiles where id = auth.uid();
  if v_me.id is null or v_me.status <> 'active' or v_me.flat_id is null then
    raise exception 'ERR_NOT_ACTIVE';
  end if;
  select * into v_slot from public.time_slots where brf_id = v_me.brf_id and id = p_slot;
  if v_slot.id is null then raise exception 'ERR_BAD_SLOT'; end if;
  if coalesce((v_rules ->> 'open')::boolean, true) = false then raise exception 'ERR_CLOSED'; end if;
  if public.slot_start(p_date, p_slot) <= now() then raise exception 'ERR_PAST'; end if;
  if p_date > public.local_today() + v_days_ahead then raise exception 'ERR_TOO_FAR'; end if;
  if exists (select 1 from public.maintenance_blocks m where m.brf_id = v_me.brf_id and m.date = p_date and (m.slot_id is null or m.slot_id = p_slot)) then
    raise exception 'ERR_CLOSED';
  end if;
  if exists (select 1 from public.bookings where brf_id = v_me.brf_id and date = p_date and slot_id = p_slot and status in ('active', 'completed')) then
    raise exception 'ERR_TAKEN';
  end if;
  if exists (select 1 from public.bookings where brf_id = v_me.brf_id and flat_id = v_me.flat_id and date = p_date and status in ('active', 'completed')) then
    raise exception 'ERR_DAY_LIMIT';
  end if;
  if (select count(*) from public.bookings
      where brf_id = v_me.brf_id and flat_id = v_me.flat_id and status in ('active', 'completed', 'no_show')
        and date >= v_week_start and date < v_week_start + 7) >= v_per_week then
    raise exception 'ERR_WEEK_LIMIT';
  end if;

  begin
    insert into public.bookings (code, flat_id, user_id, date, slot_id)
    values (public.make_booking_code(p_date), v_me.flat_id, v_me.id, p_date, p_slot)
    returning * into v_row;
  exception when unique_violation then
    raise exception 'ERR_TAKEN';
  end;

  perform public.enqueue_notification(
    array[v_me.id], 'laundry',
    'Laundry time booked', 'Tvättid bokad',
    to_char(p_date, 'YYYY-MM-DD') || ' ' || to_char(v_slot.start_time, 'HH24:MI') || '–' || to_char(v_slot.end_time, 'HH24:MI') || ' · ' || v_row.code,
    to_char(p_date, 'YYYY-MM-DD') || ' ' || to_char(v_slot.start_time, 'HH24:MI') || '–' || to_char(v_slot.end_time, 'HH24:MI') || ' · ' || v_row.code,
    '/laundry/bookings', true);
  return v_row;
end;
$$;

create or replace function public.cancel_booking(p_booking uuid)
returns public.bookings language plpgsql security definer set search_path = public as $$
declare
  v_row public.bookings;
  v_rules jsonb := coalesce(public.setting('laundry'), '{}'::jsonb);
  v_hours int := coalesce((v_rules ->> 'cancel_hours')::int, 2);
  v_admin boolean := public.has_admin('laundry');
begin
  select * into v_row from public.bookings where brf_id = public.my_brf() and id = p_booking for update;
  if v_row.id is null or (v_row.flat_id is distinct from public.my_flat() and not v_admin) then
    raise exception 'ERR_NOT_FOUND';
  end if;
  if v_row.status <> 'active' then raise exception 'ERR_NOT_ACTIVE_BOOKING'; end if;
  if not v_admin and public.slot_start(v_row.date, v_row.slot_id) - make_interval(hours => v_hours) <= now() then
    raise exception 'ERR_TOO_LATE';
  end if;
  update public.bookings set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid()
  where brf_id = public.my_brf() and id = p_booking returning * into v_row;

  perform public.enqueue_notification(
    public.flat_user_ids(array[v_row.flat_id]), 'laundry',
    'Laundry booking cancelled', 'Tvättbokning avbokad',
    v_row.code || ' · ' || to_char(v_row.date, 'YYYY-MM-DD'), v_row.code || ' · ' || to_char(v_row.date, 'YYYY-MM-DD'),
    '/laundry/bookings', true);
  if v_admin and v_row.flat_id is distinct from public.my_flat() then
    perform public.log_audit('booking.cancel', 'bookings', jsonb_build_object('code', v_row.code));
  end if;
  return v_row;
end;
$$;

create or replace function public.check_in()
returns public.bookings language plpgsql security definer set search_path = public as $$
declare
  v_row public.bookings;
  v_grace int := coalesce((public.setting('laundry') ->> 'grace_minutes')::int, 20);
  v_flat smallint := public.my_flat();
begin
  if v_flat is null then raise exception 'ERR_NOT_ACTIVE'; end if;
  select * into v_row from public.bookings
  where brf_id = public.my_brf() and flat_id = v_flat and date = public.local_today() and status in ('active', 'completed')
    and public.slot_end(date, slot_id) > now()
  order by slot_id limit 1;
  if v_row.id is null then raise exception 'ERR_NO_BOOKING'; end if;
  if v_row.checked_in_at is not null then return v_row; end if;
  if now() < public.slot_start(v_row.date, v_row.slot_id) - interval '10 minutes' then raise exception 'ERR_TOO_EARLY'; end if;
  if now() > public.slot_start(v_row.date, v_row.slot_id) + make_interval(mins => v_grace) then raise exception 'ERR_TOO_LATE'; end if;
  update public.bookings set checked_in_at = now() where id = v_row.id returning * into v_row;
  return v_row;
end;
$$;

create or replace function public.block_room(p_date date, p_slot smallint, p_reason text)
returns public.maintenance_blocks language plpgsql security definer set search_path = public as $$
declare
  v_block public.maintenance_blocks;
  r record;
begin
  if not public.has_admin('laundry') then raise exception 'ERR_FORBIDDEN'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'ERR_REASON_REQUIRED'; end if;
  insert into public.maintenance_blocks (date, slot_id, reason, created_by)
  values (p_date, p_slot, p_reason, auth.uid()) returning * into v_block;

  for r in
    update public.bookings set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid()
    where brf_id = v_block.brf_id and date = p_date and status = 'active' and (p_slot is null or slot_id = p_slot)
    returning *
  loop
    perform public.enqueue_notification(
      public.flat_user_ids(array[r.flat_id]), 'laundry',
      'Your laundry time was cancelled', 'Din tvättid har avbokats',
      'The laundry room is closed ' || to_char(p_date, 'YYYY-MM-DD') || ': ' || p_reason || '. Please book a new time.',
      'Tvättstugan är stängd ' || to_char(p_date, 'YYYY-MM-DD') || ': ' || p_reason || '. Boka gärna en ny tid.',
      '/laundry/book', true);
  end loop;

  perform public.log_audit('laundry.block', 'maintenance_blocks',
    jsonb_build_object('date', p_date, 'slot', p_slot, 'reason', p_reason));
  return v_block;
end;
$$;

create or replace function public.set_resident_status(p_user uuid, p_status public.account_status)
returns public.profiles language plpgsql security definer set search_path = public as $$
declare
  v_row public.profiles;
begin
  if not public.has_admin('residents') then raise exception 'ERR_FORBIDDEN'; end if;
  if p_user = auth.uid() then raise exception 'ERR_SELF'; end if;
  select * into v_row from public.profiles where brf_id = public.my_brf() and id = p_user for update;
  if not found then raise exception 'ERR_NOT_FOUND'; end if;
  if v_row.role = 'admin' and public.my_role() <> 'admin' then raise exception 'ERR_FORBIDDEN'; end if;
  if p_status = 'active' and v_row.role <> 'admin' and v_row.flat_id is null then raise exception 'ERR_FLAT'; end if;
  update public.profiles set
    status = p_status,
    approved_at = case when p_status = 'active' then coalesce(approved_at, now()) else approved_at end,
    deactivated_at = case when p_status = 'inactive' then now() else null end
  where id = p_user returning * into v_row;
  if v_row.id is null then raise exception 'ERR_NOT_FOUND'; end if;
  if p_status = 'inactive' then
    delete from public.push_subscriptions where user_id = p_user;
    update public.bookings set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid()
    where brf_id = v_row.brf_id and user_id = p_user and status = 'active'
      and not exists (select 1 from public.profiles o where o.brf_id = v_row.brf_id and o.flat_id = v_row.flat_id and o.status = 'active' and o.id <> p_user);
  end if;
  if p_status = 'active' then
    perform public.enqueue_notification(array[p_user], 'account',
      'Your account is approved', 'Ditt konto är godkänt',
      'Welcome to Resident Hub!', 'Välkommen till Resident Hub!', '/', true);
  end if;
  perform public.log_audit('resident.' || p_status::text, 'profiles',
    jsonb_build_object('name', v_row.full_name, 'flat', v_row.flat_id));
  return v_row;
end;
$$;

create or replace function public.resident_directory()
returns table (full_name text, flat_id smallint)
language sql stable security definer set search_path = public as $$
  select full_name, flat_id from public.profiles
  where brf_id = public.my_brf() and status = 'active' and show_in_directory and flat_id is not null and public.is_active()
  order by flat_id, full_name;
$$;

create or replace function public.my_fee()
returns table (flat_id smallint, area_sqm numeric, sek_per_sqm numeric, monthly_sek numeric, payment_ref text, valid_from date)
language sql stable security definer set search_path = public as $$
  select f.id, f.area_sqm, r.sek_per_sqm, round(f.area_sqm * r.sek_per_sqm), f.payment_ref, r.valid_from
  from public.flats f
  cross join lateral (
    select * from public.fee_rates where brf_id = f.brf_id and valid_from <= public.local_today() order by valid_from desc limit 1
  ) r
  where f.brf_id = public.my_brf() and f.id = public.my_flat() and f.area_sqm is not null;
$$;

create or replace function public.can_see_room(p_room uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.chat_rooms r
    where r.brf_id = public.my_brf() and r.id = p_room and public.is_active()
      and (r.is_public
           or public.my_flat() = any (r.flat_ids)
           or (r.includes_board and public.is_board())
           or (r.reported and public.has_admin('messages'))));
$$;

create or replace function public.pin_message(p_id uuid, p_pinned boolean)
returns void language plpgsql security definer set search_path = public as $$
declare v_room public.chat_rooms;
begin
  if not public.has_admin('messages') then raise exception 'ERR_FORBIDDEN'; end if;
  select r.* into v_room from public.chat_rooms r join public.chat_messages m on m.room_id = r.id where m.brf_id = public.my_brf() and m.id = p_id and not m.hidden;
  if not found or not v_room.is_public then raise exception 'ERR_NOT_FOUND'; end if;
  update public.chat_messages
     set pinned = p_pinned,
         pinned_at = case when p_pinned then now() end,
         pinned_by = case when p_pinned then auth.uid() end
   where id = p_id;
  insert into public.audit_log (actor_id, action, entity, details)
  values (auth.uid(), case when p_pinned then 'chat.pin' else 'chat.unpin' end, 'chat_messages', jsonb_build_object('id', p_id));
end;
$$;

create or replace function public.edit_message(p_id uuid, p_body text)
returns void language plpgsql security definer set search_path = public as $$
declare v_body text := btrim(coalesce(p_body, '')); v_msg public.chat_messages;
begin
  if v_body = '' then raise exception 'ERR_MESSAGE'; end if;
  if char_length(v_body) > 2000 then raise exception 'ERR_TOO_LONG'; end if;
  select * into v_msg from public.chat_messages
   where id = p_id and public.can_see_room(room_id) and sender_id = auth.uid() and deleted_at is null and not hidden;
  if not found then raise exception 'ERR_NOT_FOUND'; end if;
  if now() - v_msg.created_at > interval '15 minutes' then raise exception 'ERR_EDIT_EXPIRED'; end if;
  update public.chat_messages set body = v_body, edited_at = now() where id = p_id;
end;
$$;

create or replace function public.delete_message(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_msg public.chat_messages;
begin
  select * into v_msg from public.chat_messages where id = p_id and public.can_see_room(room_id) and deleted_at is null;
  if not found then raise exception 'ERR_NOT_FOUND'; end if;
  if v_msg.sender_id is distinct from auth.uid() then
    if not public.has_admin('messages') then raise exception 'ERR_FORBIDDEN'; end if;
    insert into public.audit_log (actor_id, action, entity, details)
    values (auth.uid(), 'chat.delete', 'chat_messages', jsonb_build_object('id', p_id));
  end if;
  update public.chat_messages
     set deleted_at = now(), body = '', pinned = false, pinned_at = null, pinned_by = null
   where id = p_id;
end;
$$;

create or replace function public.run_laundry_jobs()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_released int;
  v_completed int;
  v_reminders int := 0;
  r record;
begin
  with x as (
    update public.bookings b set status = 'no_show'
    from public.time_slots s
    left join public.app_settings cfg on cfg.brf_id = s.brf_id and cfg.key = 'laundry'
    where b.brf_id = s.brf_id and b.slot_id = s.id and b.status = 'active' and b.checked_in_at is null
      and ((b.date + s.start_time) at time zone 'Europe/Stockholm')
          + make_interval(mins => coalesce((cfg.value ->> 'grace_minutes')::int, 20)) < now()
    returning *
  ) select count(*) into v_released from x;

  with x as (
    update public.bookings b set status = 'completed'
    from public.time_slots s
    where b.brf_id = s.brf_id and b.slot_id = s.id and b.status = 'active' and b.checked_in_at is not null
      and ((b.date + s.end_time) at time zone 'Europe/Stockholm') < now()
    returning *
  ) select count(*) into v_completed from x;

  -- One reminder per booking, timed by the preference of the resident who booked it.
  for r in
    select b.id, b.brf_id, b.user_id, s.start_time, s.end_time,
           coalesce((cfg.value ->> 'grace_minutes')::int, 20) as grace_minutes
    from public.bookings b
    join public.time_slots s on s.brf_id = b.brf_id and s.id = b.slot_id
    left join public.app_settings cfg on cfg.brf_id = b.brf_id and cfg.key = 'laundry'
    join public.notification_preferences np on np.user_id = b.user_id and np.reminder_minutes > 0
    where b.status = 'active'
      and b.date between public.local_today() and public.local_today() + 1
      and ((b.date + s.start_time) at time zone 'Europe/Stockholm') > now()
      and ((b.date + s.start_time) at time zone 'Europe/Stockholm') - make_interval(mins => np.reminder_minutes) <= now()
      and not exists (select 1 from public.booking_reminders br where br.booking_id = b.id)
  loop
    insert into public.booking_reminders (brf_id, booking_id) values (r.brf_id, r.id) on conflict do nothing;
    if found then
      perform public.enqueue_notification(array[r.user_id], 'reminder',
        'Your laundry time starts soon', 'Din tvättid börjar snart',
        to_char(r.start_time, 'HH24:MI') || '–' || to_char(r.end_time, 'HH24:MI') || ' · Check in at the laundry room within ' || r.grace_minutes || ' minutes.',
        to_char(r.start_time, 'HH24:MI') || '–' || to_char(r.end_time, 'HH24:MI') || ' · Checka in i tvättstugan inom ' || r.grace_minutes || ' minuter.',
        '/laundry/check-in');
      v_reminders := v_reminders + 1;
    end if;
  end loop;

  insert into public.app_settings (brf_id, key, value, updated_at)
  select id, 'last_job_run', to_jsonb(now()), now() from public.brfs
  on conflict (brf_id, key) do update set value = excluded.value, updated_at = now();

  return jsonb_build_object('released', v_released, 'completed', v_completed, 'reminders', v_reminders);
end;
$$;

grant execute on function public.run_laundry_jobs() to service_role;

revoke execute on function public.setting(text), public.log_audit(text, text, jsonb)
  from public, anon, authenticated;
