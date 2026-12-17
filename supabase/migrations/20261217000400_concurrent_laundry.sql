-- Serialize booking and maintenance changes per BRF to enforce weekly quotas.

create or replace function public.book_slot(p_date date, p_slot smallint)
returns public.bookings language plpgsql security definer set search_path = public as $$
declare
  v_me public.profiles;
  v_rules jsonb;
  v_days_ahead int;
  v_per_week int;
  v_week_start date := date_trunc('week', p_date)::date;
  v_row public.bookings;
  v_slot public.time_slots;
begin
  if public.my_flat() is null then raise exception 'ERR_NOT_ACTIVE'; end if;
  perform pg_advisory_xact_lock(hashtextextended('brf.laundry:' || public.my_brf()::text, 0));
  select * into v_me from public.profiles where id = auth.uid() for share;
  if v_me.id is null or v_me.status <> 'active' or v_me.flat_id is null then
    raise exception 'ERR_NOT_ACTIVE';
  end if;
  if p_date is null then raise exception 'ERR_REQUIRED'; end if;
  v_rules := public.setting('laundry');
  v_days_ahead := coalesce((v_rules ->> 'days_ahead')::int, 30);
  v_per_week := coalesce((v_rules ->> 'per_week')::int, 3);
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

create or replace function public.block_room(p_date date, p_slot smallint, p_reason text)
returns public.maintenance_blocks language plpgsql security definer set search_path = public as $$
declare
  v_block public.maintenance_blocks;
  r record;
begin
  if not public.has_admin('laundry') then raise exception 'ERR_FORBIDDEN'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'ERR_REASON_REQUIRED'; end if;
  perform pg_advisory_xact_lock(hashtextextended('brf.laundry:' || public.my_brf()::text, 0));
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
  order by slot_id limit 1 for update;
  if v_row.id is null then raise exception 'ERR_NO_BOOKING'; end if;
  if v_row.checked_in_at is not null then return v_row; end if;
  if now() < public.slot_start(v_row.date, v_row.slot_id) - interval '10 minutes' then raise exception 'ERR_TOO_EARLY'; end if;
  if now() > public.slot_start(v_row.date, v_row.slot_id) + make_interval(mins => v_grace) then raise exception 'ERR_TOO_LATE'; end if;
  update public.bookings set checked_in_at = now() where id = v_row.id returning * into v_row;
  return v_row;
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
  if not pg_try_advisory_xact_lock(hashtextextended('brf.laundry.jobs', 0)) then
    return jsonb_build_object('already_running', true);
  end if;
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
