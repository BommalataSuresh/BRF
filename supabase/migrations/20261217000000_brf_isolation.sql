-- Existing rows belong to Lindgården. Membership is derived from the signed-in profile.
create table public.brfs (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique check (slug ~ '^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$'),
  name text not null check (char_length(btrim(name)) between 2 and 120),
  first_admin_email text
);
alter table public.brfs enable row level security;
revoke all on public.brfs from public, anon, authenticated;
grant select (id, slug, name) on public.brfs to authenticated;

insert into public.brfs (id, slug, name)
values ('00000000-0000-0000-0000-000000000001', 'lindgarden',
        coalesce((select value ->> 'name' from public.app_settings where key = 'building'), 'Brf Lindgården'));

alter table public.profiles add column brf_id uuid not null
  default '00000000-0000-0000-0000-000000000001' references public.brfs;

create function public.my_brf()
returns uuid language sql stable security definer set search_path = public as $$
  select brf_id from public.profiles where id = auth.uid();
$$;

-- An explicit default for operator scripts importing legacy data.
create function public.write_brf()
returns uuid language sql stable set search_path = public as $$
  select case when auth.uid() is null then '00000000-0000-0000-0000-000000000001'::uuid
              else public.my_brf() end;
$$;

revoke execute on function public.my_brf(), public.write_brf() from public, anon;
grant execute on function public.my_brf(), public.write_brf() to authenticated, service_role;
create policy brfs_read on public.brfs for select to authenticated using (id = (select public.my_brf()));

do $$
declare t text;
begin
  foreach t in array array[
    'flats', 'profiles', 'admin_permissions', 'time_slots', 'app_settings', 'bookings',
    'maintenance_blocks', 'laundry_machines', 'machine_reports', 'notices', 'meetings',
    'meeting_rsvps', 'meeting_minutes', 'chat_rooms', 'chat_messages', 'board_members',
    'contacts', 'fee_rates', 'payment_records', 'info_pages', 'notifications',
    'notification_preferences', 'push_subscriptions', 'notification_deliveries',
    'booking_reminders', 'audit_log']
  loop
    if t <> 'profiles' then
      execute format('alter table public.%I add column brf_id uuid not null default %L references public.brfs',
                     t, '00000000-0000-0000-0000-000000000001');
    end if;
    execute format('alter table public.%I alter column brf_id set default public.write_brf()', t);
    execute format('create index on public.%I (brf_id)', t);
    -- Restrictive policies apply in addition to the existing role and flat rules.
    execute format('create policy brf_scope on public.%I as restrictive for all to authenticated
      using (brf_id = (select public.my_brf())) with check (brf_id = (select public.my_brf()))', t);
  end loop;
end $$;

-- Replace parent keys that are meaningful only within a BRF.
do $$
declare k record;
begin
  for k in
    select c.conrelid::regclass as child, c.conname, a.attname as child_key,
           c.confrelid::regclass as parent, b.attname as parent_key, c.confdeltype
    from pg_constraint c
    join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
    join pg_attribute b on b.attrelid = c.confrelid and b.attnum = c.confkey[1]
    where c.contype = 'f' and c.confrelid in ('public.flats'::regclass, 'public.time_slots'::regclass)
  loop
    execute format('alter table %s drop constraint %I', k.child, k.conname);
  end loop;
end $$;

alter table public.flats drop constraint flats_pkey, drop constraint flats_id_check,
  alter column area_sqm drop not null, add primary key (brf_id, id), add check (id > 0);
alter table public.time_slots drop constraint time_slots_pkey, add primary key (brf_id, id);
alter table public.app_settings drop constraint app_settings_pkey, add primary key (brf_id, key);
alter table public.info_pages drop constraint info_pages_pkey, add primary key (brf_id, slug);
alter table public.fee_rates drop constraint fee_rates_valid_from_key, add unique (brf_id, valid_from);
alter table public.payment_records drop constraint payment_records_flat_id_period_key, add unique (brf_id, flat_id, period);

alter table public.profiles add foreign key (brf_id, flat_id) references public.flats;
alter table public.bookings add foreign key (brf_id, flat_id) references public.flats,
  add foreign key (brf_id, slot_id) references public.time_slots;
alter table public.maintenance_blocks add foreign key (brf_id, slot_id) references public.time_slots;
alter table public.machine_reports add foreign key (brf_id, flat_id) references public.flats;
alter table public.meeting_rsvps add foreign key (brf_id, flat_id) references public.flats;
alter table public.chat_messages add foreign key (brf_id, sender_flat) references public.flats;
alter table public.board_members add foreign key (brf_id, flat_id) references public.flats;
alter table public.payment_records add foreign key (brf_id, flat_id) references public.flats;

-- Keep globally unique resource IDs and enforce that every relationship stays in the BRF.
do $$
declare t text; k record;
begin
  foreach t in array array['profiles', 'bookings', 'laundry_machines', 'meetings', 'chat_rooms', 'notifications'] loop
    execute format('alter table public.%I add unique (brf_id, id)', t);
  end loop;
  for k in
    select c.conrelid::regclass as child, c.conname, a.attname as child_key,
           c.confrelid::regclass as parent, c.confdeltype
    from pg_constraint c
    join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
    where c.contype = 'f' and c.connamespace = 'public'::regnamespace and cardinality(c.confkey) = 1
      and c.confrelid in ('public.profiles'::regclass, 'public.bookings'::regclass, 'public.laundry_machines'::regclass,
                          'public.meetings'::regclass, 'public.chat_rooms'::regclass, 'public.notifications'::regclass)
  loop
    execute format('alter table %s drop constraint %I, add constraint %I
      foreign key (brf_id, %I) references %s (brf_id, id)%s',
      k.child, k.conname, k.conname, k.child_key, k.parent,
      case k.confdeltype when 'c' then ' on delete cascade'
        when 'n' then format(' on delete set null (%I)', k.child_key) else '' end);
  end loop;
end $$;

alter table public.bookings drop constraint bookings_code_key, add unique (brf_id, code);
drop index public.bookings_one_per_slot;
drop index public.bookings_one_per_flat_day;
create unique index bookings_one_per_slot on public.bookings (brf_id, date, slot_id)
  where status in ('active', 'completed');
create unique index bookings_one_per_flat_day on public.bookings (brf_id, flat_id, date)
  where status in ('active', 'completed');

-- The application uses channel slugs, including for links and notifications.
alter table public.chat_rooms add column if not exists channel text, add column if not exists reported boolean not null default false;
update public.chat_rooms set channel = 'general' where is_public and channel is null;
drop index if exists public.chat_rooms_one_public;
create unique index chat_rooms_brf_channel on public.chat_rooms (brf_id, channel) where is_public;
alter table public.chat_rooms add check (is_public = (channel is not null));

drop policy flats_read on public.flats;
create policy flats_read on public.flats for select to authenticated using (public.is_active());
create policy flats_create on public.flats for insert to authenticated with check (public.has_admin('residents'));
drop policy time_slots_read on public.time_slots;
create policy time_slots_read on public.time_slots for select to authenticated using (public.is_active());

-- Narrow direct updates to fields used by the app. Privileged workflows use RPCs.
revoke update on public.chat_rooms, public.chat_messages, public.notifications, public.notification_deliveries from authenticated;
grant update (status) on public.chat_rooms to authenticated;
grant update (hidden) on public.chat_messages to authenticated;
grant update (read_at) on public.notifications to authenticated;
grant update (status, attempts, error) on public.notification_deliveries to authenticated;
drop policy messages_moderate on public.chat_messages;
create policy messages_moderate on public.chat_messages for update to authenticated
  using (public.has_admin('messages') and public.can_see_room(room_id))
  with check (public.has_admin('messages') and public.can_see_room(room_id));
