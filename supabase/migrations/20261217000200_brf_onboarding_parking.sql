-- Each BRF has two numbered admin positions. The unique constraint also covers
-- simultaneous promotions, and inactive admins retain their position until demoted.
alter table public.profiles add column admin_slot smallint;
with admins as (
  select id, row_number() over (partition by brf_id order by created_at, id) as slot
  from public.profiles where role = 'admin'
)
update public.profiles p set admin_slot = admins.slot from admins where p.id = admins.id;

alter table public.profiles
  add constraint profiles_admin_slot_check check (
    (role = 'admin' and admin_slot is not null and admin_slot between 1 and 2)
    or (role <> 'admin' and admin_slot is null)
  ),
  add unique (brf_id, admin_slot);

create function public.valid_mobile(p_phone text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_phone ~ '^\+?[0-9][0-9 ()-]{5,24}$'
                  and length(regexp_replace(p_phone, '[^0-9]', '', 'g')) between 7 and 15, false);
$$;

-- Direct account edits affect only the caller's personal settings. Role and
-- tenancy changes enter through the checked workflows below.
drop policy profiles_update_own on public.profiles;
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create or replace function public.protect_profile_fields()
returns trigger language plpgsql security invoker set search_path = public as $$
begin
  if current_user in ('authenticated', 'anon') and
     (new.id, new.brf_id, new.email, new.role, new.status, new.flat_id, new.admin_slot, new.approved_at, new.deactivated_at, new.created_at)
        is distinct from
     (old.id, old.brf_id, old.email, old.role, old.status, old.flat_id, old.admin_slot, old.approved_at, old.deactivated_at, old.created_at) then
    raise exception 'ERR_PROTECTED_FIELD';
  end if;
  -- Pre-existing admins can register their number through Settings.
  if new.role = 'admin' and (tg_op = 'INSERT' or new.role is distinct from old.role
      or new.phone is distinct from old.phone or new.email is distinct from old.email
      or (new.status = 'active' and new.status is distinct from old.status)) then
    if not public.valid_mobile(new.phone) or new.email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
      raise exception 'ERR_ADMIN_CONTACT';
    end if;
  end if;
  return new;
end;
$$;

create trigger profiles_protect_insert before insert on public.profiles
  for each row execute function public.protect_profile_fields();

create function public.next_admin_slot(p_brf uuid)
returns smallint language plpgsql security definer set search_path = public as $$
declare v_slot smallint;
begin
  perform 1 from public.brfs where id = p_brf for update;
  select s into v_slot from generate_series(1, 2) s
  where not exists (select 1 from public.profiles p where p.brf_id = p_brf and p.admin_slot = s)
  order by s limit 1;
  if v_slot is null then raise exception 'ERR_ADMIN_LIMIT'; end if;
  return v_slot;
end;
$$;

create function public.set_resident_role(p_user uuid, p_role public.user_role, p_sections text[])
returns void language plpgsql security definer set search_path = public as $$
declare v_target public.profiles;
begin
  if not public.has_admin('system') then raise exception 'ERR_FORBIDDEN'; end if;
  if p_user = auth.uid() then raise exception 'ERR_SELF'; end if;
  select * into v_target from public.profiles where id = p_user and brf_id = public.my_brf() for update;
  if not found then raise exception 'ERR_NOT_FOUND'; end if;
  if (p_role = 'admin' or v_target.role = 'admin') and public.my_role() <> 'admin' then
    raise exception 'ERR_FORBIDDEN';
  end if;
  if p_role = 'admin' and v_target.role <> 'admin' and v_target.status <> 'active' then
    raise exception 'ERR_NOT_ACTIVE';
  end if;
  if p_role = 'admin' and not exists (
    select 1 from auth.users where id = p_user and email_confirmed_at is not null and lower(email) = lower(v_target.email)
  ) then raise exception 'ERR_EMAIL_NOT_CONFIRMED'; end if;
  if p_role <> 'admin' and v_target.status = 'active' and v_target.flat_id is null then
    raise exception 'ERR_FLAT';
  end if;

  update public.profiles set role = p_role,
    admin_slot = case when p_role = 'admin' then coalesce(v_target.admin_slot, public.next_admin_slot(v_target.brf_id)) end
  where id = p_user;

  delete from public.admin_permissions where user_id = p_user;
  if p_role in ('board', 'treasurer') then
    insert into public.admin_permissions (brf_id, user_id, section)
    select distinct v_target.brf_id, p_user, section
    from unnest(p_sections) as sections(section)
    where section not in ('system');
  end if;
  perform public.log_audit('resident.role', 'profiles', jsonb_build_object('id', p_user, 'role', p_role));
end;
$$;

create function public.assign_resident_flat(p_user uuid, p_flat smallint)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.has_admin('residents') then raise exception 'ERR_FORBIDDEN'; end if;
  if not exists (select 1 from public.flats where brf_id = public.my_brf() and id = p_flat) then
    raise exception 'ERR_FLAT';
  end if;
  update public.profiles set flat_id = p_flat where id = p_user and brf_id = public.my_brf()
    and (role <> 'admin' or public.my_role() = 'admin');
  if not found then raise exception 'ERR_NOT_FOUND'; end if;
  perform public.log_audit('resident.flat', 'profiles', jsonb_build_object('id', p_user, 'flat', p_flat));
end;
$$;

-- Only the product team provisions associations. The first admin claims the
-- invitation using an authenticated account with the matching confirmed email.
create function public.seed_brf_channels(p_brf uuid)
returns void language sql set search_path = public as $$
  insert into public.chat_rooms (brf_id, topic, subject, flat_ids, is_public, channel)
  select p_brf, 'other', channel, array[0]::smallint[], true, channel
  from unnest(array['general', 'water-leaks', 'noise', 'parking', 'lost-and-found']) as channels(channel)
  on conflict (brf_id, channel) where is_public do nothing;
$$;

select public.seed_brf_channels('00000000-0000-0000-0000-000000000001');

create function public.provision_brf(p_slug text, p_name text, p_admin_email text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_brf uuid;
begin
  if p_admin_email is null or btrim(p_admin_email) !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' then
    raise exception 'ERR_EMAIL';
  end if;
  insert into public.brfs (slug, name, first_admin_email)
  values (lower(btrim(p_slug)), btrim(p_name), lower(btrim(p_admin_email)))
  returning id into v_brf;

  insert into public.app_settings (brf_id, key, value)
  values (v_brf, 'building', jsonb_build_object('name', btrim(p_name)));
  insert into public.time_slots (brf_id, id, name_en, name_sv, start_time, end_time) values
    (v_brf, 1, 'Morning', 'Förmiddag', '08:00', '12:00'),
    (v_brf, 2, 'Afternoon', 'Eftermiddag', '12:00', '17:00'),
    (v_brf, 3, 'Evening', 'Kväll', '17:00', '21:00');
  perform public.seed_brf_channels(v_brf);
  return v_brf;
end;
$$;

create function public.registration_brf(p_slug text, p_flat smallint)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.brfs b where b.slug = p_slug
      and (p_flat is null or exists (select 1 from public.flats f where f.brf_id = b.id and f.id = p_flat))
  );
$$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_flat smallint;
  v_brf uuid;
  v_name text := left(btrim(coalesce(new.raw_user_meta_data ->> 'full_name', '')), 80);
  v_phone text := btrim(new.raw_user_meta_data ->> 'phone');
begin
  select id into v_brf from public.brfs where slug = coalesce(new.raw_user_meta_data ->> 'brf', 'lindgarden');
  if not found then raise exception 'ERR_BRF'; end if;
  select id into v_flat from public.flats where brf_id = v_brf and id::text = new.raw_user_meta_data ->> 'flat_id';
  insert into public.profiles (id, brf_id, full_name, email, phone, flat_id, language)
  values (new.id, v_brf, v_name, coalesce(new.email, ''), case when public.valid_mobile(v_phone) then v_phone end,
          v_flat, case when new.raw_user_meta_data ->> 'language' = 'en' then 'en' else 'sv' end);
  insert into public.notification_preferences (brf_id, user_id) values (v_brf, new.id);

  perform public.enqueue_notification(array(
    select p.id from public.profiles p
    where p.brf_id = v_brf and p.status = 'active' and
      (p.role = 'admin' or (p.role in ('board', 'treasurer') and exists (
        select 1 from public.admin_permissions a where a.user_id = p.id and a.section = 'residents')))
  ), 'admin', 'New resident waiting for approval', 'Ny boende väntar på godkännande',
    v_name || ' · ' || coalesce(v_flat::text, '?'), v_name || ' · ' || coalesce(v_flat::text, '?'),
    '/admin/residents');
  return new;
end;
$$;

create function public.has_brf_admin_invite()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.brfs b
    join public.profiles p on p.brf_id = b.id
    join auth.users u on u.id = p.id
    where p.id = auth.uid() and p.status = 'pending'
      and u.email_confirmed_at is not null and lower(u.email) = b.first_admin_email
  );
$$;

create function public.claim_brf_admin(p_phone text)
returns void language plpgsql security definer set search_path = public as $$
declare v_brf uuid := public.my_brf(); v_email text;
begin
  -- Lock in the same order used for promotions.
  perform 1 from public.profiles where id = auth.uid() for update;
  select first_admin_email into v_email from public.brfs where id = v_brf for update;
  if v_email is null or not public.has_brf_admin_invite() then raise exception 'ERR_FORBIDDEN'; end if;
  if not public.valid_mobile(btrim(p_phone)) then raise exception 'ERR_ADMIN_CONTACT'; end if;

  update public.profiles
    set role = 'admin', admin_slot = public.next_admin_slot(v_brf), status = 'active',
        phone = btrim(p_phone), email = v_email, approved_at = now()
    where id = auth.uid();
  update public.brfs set first_admin_email = null where id = v_brf;
  perform public.log_audit('resident.admin_claim', 'profiles');
end;
$$;

-- Chat metadata and report status are written through the application workflows.
revoke insert on public.chat_rooms, public.chat_messages from authenticated;
grant insert (brf_id, topic, subject, flat_ids, includes_board, created_by) on public.chat_rooms to authenticated;
grant insert (brf_id, room_id, sender_id, sender_flat, body) on public.chat_messages to authenticated;
drop policy rooms_insert on public.chat_rooms;
create policy rooms_insert on public.chat_rooms for insert to authenticated with check (
  public.is_active() and created_by = auth.uid() and public.my_flat() = any (flat_ids) and not is_public
  and not exists (
    select 1 from unnest(flat_ids) as members(flat)
    where not exists (select 1 from public.flats f where f.brf_id = chat_rooms.brf_id and f.id = flat)
  )
);
drop policy messages_insert on public.chat_messages;
create policy messages_insert on public.chat_messages for insert to authenticated with check (
  sender_id = auth.uid() and public.can_see_room(room_id) and hidden = false and not pinned
  and (sender_flat = public.my_flat() or (sender_flat is null and public.is_board()
    and exists (select 1 from public.chat_rooms r where r.id = room_id and (r.is_public or r.includes_board))))
);

create function public.report_room(p_room uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.chat_rooms set reported = true
  where id = p_room and brf_id = public.my_brf() and public.my_flat() = any (flat_ids) and not is_public;
  if not found then raise exception 'ERR_NOT_FOUND'; end if;
end;
$$;

create function public.chat_members()
returns table (flat_id smallint, is_admin boolean) language sql stable security definer set search_path = public as $$
  select p.flat_id, bool_or(p.role = 'admin') from public.profiles p
  where p.brf_id = public.my_brf() and p.status = 'active' and p.flat_id is not null and public.is_active()
  group by p.flat_id order by p.flat_id;
$$;

revoke execute on function public.next_admin_slot(uuid), public.seed_brf_channels(uuid),
  public.provision_brf(text, text, text), public.registration_brf(text, smallint),
  public.has_brf_admin_invite(), public.claim_brf_admin(text), public.set_resident_role(uuid, public.user_role, text[]),
  public.assign_resident_flat(uuid, smallint), public.report_room(uuid), public.chat_members()
  from public, anon, authenticated;
grant execute on function public.provision_brf(text, text, text) to service_role;
grant execute on function public.registration_brf(text, smallint) to anon, authenticated;
grant execute on function public.has_brf_admin_invite(), public.claim_brf_admin(text), public.set_resident_role(uuid, public.user_role, text[]),
  public.assign_resident_flat(uuid, smallint), public.report_room(uuid), public.chat_members() to authenticated;

-- Parking spaces have at most one assigned flat. Residents see their own assignments.
create table public.parking_spaces (
  id uuid primary key default gen_random_uuid(),
  brf_id uuid not null default public.write_brf() references public.brfs,
  label text not null check (char_length(btrim(label)) between 1 and 80),
  flat_id smallint,
  unique (brf_id, label),
  foreign key (brf_id, flat_id) references public.flats
);
alter table public.parking_spaces enable row level security;
revoke all on public.parking_spaces from public, anon, authenticated;
grant select, delete on public.parking_spaces to authenticated;
grant insert (label), update (flat_id) on public.parking_spaces to authenticated;
create policy parking_brf on public.parking_spaces as restrictive for all to authenticated
  using (brf_id = (select public.my_brf())) with check (brf_id = (select public.my_brf()));
create policy parking_read on public.parking_spaces for select to authenticated using (flat_id = public.my_flat());
create policy parking_manage on public.parking_spaces for all to authenticated
  using (public.has_admin('parking')) with check (public.has_admin('parking'));

alter table public.admin_permissions drop constraint admin_permissions_section_check;
alter table public.admin_permissions add constraint admin_permissions_section_check check (section in (
  'dashboard', 'residents', 'laundry', 'community', 'machines', 'messages', 'fees', 'contacts', 'notifications', 'system', 'parking'));
