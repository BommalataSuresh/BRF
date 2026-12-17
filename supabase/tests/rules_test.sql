-- Database tests for Resident Hub. Run with scripts/test-db.sh (plain Postgres) or in the Supabase SQL editor on STAGING.
-- Every check raises an exception when it fails; the script ends with "ALL DATABASE TESTS PASSED".
\set ON_ERROR_STOP on
set client_min_messages = warning;

create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), false);
  if p is null then execute 'reset role'; else execute 'set role authenticated'; end if;
end $$;

create or replace function pg_temp.expect_error(p_sql text, p_code text) returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_code || '%' then
      raise exception 'expected % but got: % (%)', p_code, sqlerrm, p_sql;
    end if;
    return;
  end;
  raise exception 'expected % but statement succeeded: %', p_code, p_sql;
end $$;

-- Test users
insert into auth.users (id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-000000000402', 'anna@test.se', '{"full_name":"Anna Lindberg","flat_id":"402","language":"en"}'),
 ('00000000-0000-0000-0000-000000000303', 'omar@test.se', '{"full_name":"Omar Said","flat_id":"303"}'),
 ('00000000-0000-0000-0000-000000000701', 'erik@test.se', '{"full_name":"Erik Lindqvist","flat_id":"701"}'),
 ('00000000-0000-0000-0000-000000000304', 'sara@test.se', '{"full_name":"Sara Ahmed","flat_id":"304"}'),
 ('00000000-0000-0000-0000-000000000999', 'new@test.se',  '{"full_name":"New Person","flat_id":"204"}');

do $$ begin
  if (select status from profiles where id = '00000000-0000-0000-0000-000000000999') <> 'pending' then
    raise exception 'new sign-ups must start as pending'; end if;
  if not exists (select 1 from notification_preferences where user_id = '00000000-0000-0000-0000-000000000402') then
    raise exception 'preferences row missing'; end if;
end $$;

update profiles set status = 'active' where id <> '00000000-0000-0000-0000-000000000999';
update profiles set role = 'admin', admin_slot = 1, phone = '+46700000001' where id = '00000000-0000-0000-0000-000000000701';
update profiles set role = 'treasurer' where id = '00000000-0000-0000-0000-000000000304';
insert into admin_permissions values ('00000000-0000-0000-0000-000000000304', 'fees');

-- ----- Booking rules (as Anna, flat 402) -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
do $$ declare b bookings; d date := local_today() + 3; begin
  b := book_slot(d, 2::smallint);
  if b.flat_id <> 402 or b.code not like 'TV-%' then raise exception 'booking wrong: %', b; end if;
end $$;
-- one booking per flat per day
select pg_temp.expect_error('select book_slot(local_today() + 3, 3::smallint)', 'ERR_DAY_LIMIT');
-- more than 30 days ahead
select pg_temp.expect_error('select book_slot(local_today() + 31, 1::smallint)', 'ERR_TOO_FAR');
-- in the past
select pg_temp.expect_error('select book_slot(local_today() - 1, 1::smallint)', 'ERR_PAST');

-- weekly limit: book 3 different days in one future week, the 4th fails
do $$ declare ws date := date_trunc('week', local_today() + 14)::date; begin
  perform book_slot(ws, 1::smallint);
  perform book_slot(ws + 1, 1::smallint);
  perform book_slot(ws + 2, 1::smallint);
end $$;
select pg_temp.expect_error('select book_slot(date_trunc(''week'', local_today() + 14)::date + 3, 1::smallint)', 'ERR_WEEK_LIMIT');

-- ----- Double booking (as Omar, flat 303) -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000303');
select pg_temp.expect_error('select book_slot(local_today() + 3, 2::smallint)', 'ERR_TAKEN');
do $$ declare n int; begin
  -- Omar sees the slot as taken but cannot see whose booking it is
  select count(*) into n from bookings where flat_id = 402;
  if n <> 0 then raise exception 'resident can read another flat''s bookings'; end if;
  if (select state from slot_availability(local_today() + 3, local_today() + 3) where slot_id = 2) <> 'taken' then
    raise exception 'availability should say taken'; end if;
  if (select booking_code from slot_availability(local_today() + 3, local_today() + 3) where slot_id = 2) is not null then
    raise exception 'availability leaks booking code'; end if;
end $$;
-- Omar cannot cancel Anna's booking
select pg_temp.expect_error($q$select cancel_booking((select id from bookings limit 1))$q$, 'ERR_NOT_FOUND');
-- direct insert into bookings is not allowed (only through book_slot)
select pg_temp.expect_error($q$insert into bookings (code, flat_id, date, slot_id) values ('X', 303, local_today() + 5, 1)$q$, 'row-level security');

-- ----- Cancellation cutoff -----
reset role;
insert into bookings (code, flat_id, user_id, date, slot_id)
select 'TV-SOON', 303, '00000000-0000-0000-0000-000000000303', (now() at time zone 'Europe/Stockholm' + interval '1 hour')::date, s.id
from time_slots s
where (((now() at time zone 'Europe/Stockholm' + interval '1 hour')::date + s.start_time) at time zone 'Europe/Stockholm') between now() and now() + interval '2 hours'
limit 1;
select pg_temp.as_user('00000000-0000-0000-0000-000000000303');
do $$ begin
  if exists (select 1 from bookings where code = 'TV-SOON') then
    begin
      perform cancel_booking((select id from bookings where code = 'TV-SOON'));
      raise exception 'late cancellation should fail';
    exception when others then
      if sqlerrm not like '%ERR_TOO_LATE%' then raise; end if;
    end;
  end if;
end $$;
-- Anna can cancel her booking 3 days ahead
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
do $$ declare b bookings; begin
  b := cancel_booking((select id from bookings where flat_id = 402 and date = local_today() + 3));
  if b.status <> 'cancelled' then raise exception 'cancel failed'; end if;
end $$;

-- ----- Inactive / pending users cannot book -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000999');
select pg_temp.expect_error('select book_slot(local_today() + 4, 1::smallint)', 'ERR_NOT_ACTIVE');
do $$ begin
  if exists (select 1 from notices) then raise exception 'pending user can read notices'; end if;
end $$;

-- ----- Protected profile fields -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
select pg_temp.expect_error($q$update profiles set role = 'admin', admin_slot = 1, phone = '+46700000001' where id = auth.uid()$q$, 'ERR_PROTECTED_FIELD');
select pg_temp.expect_error($q$update profiles set flat_id = 101 where id = auth.uid()$q$, 'ERR_PROTECTED_FIELD');
update profiles set full_name = 'Anna L.' where id = auth.uid();
do $$ begin
  if (select count(*) from profiles) <> 1 then raise exception 'resident can read other profiles'; end if;
end $$;

-- ----- Payment records: treasurer only -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000304');
insert into payment_records (flat_id, period, amount_sek, paid_on) values (402, date_trunc('month', now())::date, 4250, current_date);
select pg_temp.as_user('00000000-0000-0000-0000-000000000701'); -- admin, not treasurer
do $$ begin
  if exists (select 1 from payment_records) then raise exception 'admin can read payment records'; end if;
end $$;
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
do $$ begin
  if exists (select 1 from payment_records) then raise exception 'resident can read payment records'; end if;
end $$;

-- ----- Admin sections: treasurer has only "fees" -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000304');
select pg_temp.expect_error($q$insert into notices (category, title, body) values ('general', 'Hello', 'x')$q$, 'row-level security');
select pg_temp.expect_error($q$select block_room(local_today() + 5, 1::smallint, 'test')$q$, 'ERR_FORBIDDEN');
insert into fee_rates (valid_from, sek_per_sqm) values ('2027-01-01', 64.00);

-- ----- Admin: close the room cancels affected bookings and tells the flat -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
select book_slot(local_today() + 6, 1::smallint);
select pg_temp.as_user('00000000-0000-0000-0000-000000000701');
select block_room(local_today() + 6, null, 'Dryer service');
reset role;
do $$ begin
  if (select status from bookings where flat_id = 402 and date = local_today() + 6) <> 'cancelled' then
    raise exception 'block_room did not cancel booking'; end if;
  if not exists (select 1 from notifications where user_id = '00000000-0000-0000-0000-000000000402' and title_en = 'Your laundry time was cancelled') then
    raise exception 'no cancellation notification'; end if;
  if not exists (select 1 from audit_log where action = 'laundry.block') then raise exception 'not audited'; end if;
end $$;
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
select pg_temp.expect_error('select book_slot(local_today() + 6, 2::smallint)', 'ERR_CLOSED');

-- ----- Notices: publishing notifies everyone and is audited -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000701');
insert into notices (category, title, body, important) values ('general', 'Water off on Monday', 'Between 09 and 12.', true);
reset role;
do $$ begin
  if (select count(*) from notifications where title_sv = 'Viktigt anslag') <> 4 then raise exception 'notice not sent to all 4 active users'; end if;
  if not exists (select 1 from notification_deliveries d join notifications n on n.id = d.notification_id where n.title_en = 'Important notice' and d.channel = 'email') then
    raise exception 'important notice should queue email'; end if;
  if not exists (select 1 from audit_log where action = 'notices.insert') then raise exception 'notice not audited'; end if;
end $$;

-- ----- RSVP: one answer per flat -----
reset role;
insert into meetings (title, starts_at, location) values ('Test meeting', now() + interval '7 days', 'Room');
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
insert into meeting_rsvps (meeting_id, flat_id, answer, user_id) select id, 402, 'yes', auth.uid() from meetings where title = 'Test meeting';
select pg_temp.expect_error($q$insert into meeting_rsvps (meeting_id, flat_id, answer, user_id) select id, 402, 'no', auth.uid() from meetings where title = 'Test meeting'$q$, 'duplicate key');
select pg_temp.expect_error($q$insert into meeting_rsvps (meeting_id, flat_id, answer, user_id) select id, 303, 'no', auth.uid() from meetings where title = 'Test meeting'$q$, 'row-level security');

-- ----- Chat: only the flats in a conversation can read it -----
insert into chat_rooms (topic, subject, flat_ids, created_by) values ('water_leak', 'Dripping ceiling', '{402,303}', auth.uid());
insert into chat_messages (room_id, sender_id, sender_flat, body) select id, auth.uid(), 402, 'Hi, could you check under your sink?' from chat_rooms where not is_public;
select pg_temp.expect_error($q$insert into chat_messages (room_id, sender_id, sender_flat, body) select id, auth.uid(), 303, 'spoof' from chat_rooms$q$, 'row-level security');
select pg_temp.as_user('00000000-0000-0000-0000-000000000303');
do $$ begin
  if (select count(*) from chat_messages) <> 1 then raise exception 'flat 303 should see the message'; end if;
  if not exists (select 1 from notifications where user_id = auth.uid() and kind = 'chat') then raise exception 'no chat notification'; end if;
end $$;
select pg_temp.as_user('00000000-0000-0000-0000-000000000304'); -- treasurer, not in the conversation, no messages permission
do $$ begin
  if exists (select 1 from chat_messages) then raise exception 'outsider can read the conversation'; end if;
end $$;

-- ----- Board contact consent -----
reset role;
select pg_temp.expect_error($q$insert into board_members (name, role_title, phone, consent) values ('X', 'Ledamot', '070', false)$q$, 'board_contact_needs_consent');

-- ----- Check-in window and no-show release -----
reset role;
delete from bookings where flat_id = 303;
-- a booking that started 30 minutes ago, not checked in → no-show
insert into bookings (code, flat_id, user_id, date, slot_id)
select 'TV-NOSHOW', 303, '00000000-0000-0000-0000-000000000303', (now() at time zone 'Europe/Stockholm')::date, s.id
from time_slots s
where ((now() at time zone 'Europe/Stockholm')::date + s.start_time) at time zone 'Europe/Stockholm' < now() - interval '21 minutes'
  and ((now() at time zone 'Europe/Stockholm')::date + s.end_time) at time zone 'Europe/Stockholm' > now()
limit 1;
select run_laundry_jobs();
do $$ begin
  if exists (select 1 from bookings where code = 'TV-NOSHOW' and status <> 'no_show') then raise exception 'no-show not released'; end if;
end $$;

-- ----- Resident approval -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
select pg_temp.expect_error($q$select set_resident_status('00000000-0000-0000-0000-000000000999', 'active')$q$, 'ERR_FORBIDDEN');
select pg_temp.as_user('00000000-0000-0000-0000-000000000701');
select set_resident_status('00000000-0000-0000-0000-000000000999', 'active');
reset role;
do $$ begin
  if (select status from profiles where id = '00000000-0000-0000-0000-000000000999') <> 'active' then raise exception 'approval failed'; end if;
end $$;

-- ----- My fee: amount for own flat only -----
select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
do $$ declare f record; begin
  select * into f from my_fee();
  if f.flat_id <> 402 or f.monthly_sek <> 4250 then raise exception 'fee wrong: %', f; end if;
end $$;

-- ----- Second BRF: confirmed onboarding and two admin positions -----
select pg_temp.as_user(null);
set role service_role;
select provision_brf('test-brf', 'Test BRF', 'owner@test.se');
reset role;

insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
 ('10000000-0000-0000-0000-000000000001', 'owner@test.se', null, '{"brf":"test-brf"}'),
 ('10000000-0000-0000-0000-000000000002', 'second@test.se', now(), '{"brf":"test-brf","phone":"+46700000002","role":"admin","flat_id":"402"}'),
 ('10000000-0000-0000-0000-000000000003', 'third@test.se', now(), '{"brf":"test-brf","phone":"+46700000003"}');

select pg_temp.as_user('10000000-0000-0000-0000-000000000002');
select pg_temp.expect_error($q$select claim_brf_admin('+46700000002')$q$, 'ERR_FORBIDDEN');
do $$ begin
  if (select role from profiles where id = auth.uid()) is distinct from 'resident'::user_role then
    raise exception 'sign-up metadata granted admin rights';
  end if;
end $$;

select pg_temp.as_user('10000000-0000-0000-0000-000000000001');
select pg_temp.expect_error($q$select claim_brf_admin('+46700000001')$q$, 'ERR_FORBIDDEN');
select pg_temp.as_user(null);
update auth.users set email_confirmed_at = now() where email = 'owner@test.se';
select pg_temp.as_user('10000000-0000-0000-0000-000000000001');
select pg_temp.expect_error($q$select claim_brf_admin('123')$q$, 'ERR_ADMIN_CONTACT');
select claim_brf_admin('+46700000001');
select pg_temp.expect_error($q$select claim_brf_admin('+46700000001')$q$, 'ERR_FORBIDDEN');

insert into flats (id, area_sqm, payment_ref) values (402, 62, '402'), (2660, 72, '2660');
select pg_temp.expect_error($q$select set_resident_status('10000000-0000-0000-0000-000000000002', 'active')$q$, 'ERR_FLAT');
select assign_resident_flat('10000000-0000-0000-0000-000000000002', 402::smallint);
select assign_resident_flat('10000000-0000-0000-0000-000000000003', 2660::smallint);
select set_resident_status('10000000-0000-0000-0000-000000000002', 'active');
select set_resident_status('10000000-0000-0000-0000-000000000003', 'active');
select set_resident_role('10000000-0000-0000-0000-000000000002', 'admin', '{}');
select pg_temp.expect_error($q$select set_resident_role('10000000-0000-0000-0000-000000000003', 'admin', '{}')$q$, 'ERR_ADMIN_LIMIT');
select pg_temp.expect_error($q$select assign_resident_flat('00000000-0000-0000-0000-000000000402', 402::smallint)$q$, 'ERR_NOT_FOUND');
select pg_temp.expect_error($q$select set_resident_status('00000000-0000-0000-0000-000000000402', 'inactive')$q$, 'ERR_NOT_FOUND');
select pg_temp.expect_error($q$select set_resident_role('00000000-0000-0000-0000-000000000402', 'admin', '{}')$q$, 'ERR_NOT_FOUND');
select pg_temp.expect_error($q$update profiles set phone = null where id = auth.uid()$q$, 'ERR_ADMIN_CONTACT');
do $$ begin
  if (select count(*) from profiles) <> 3 or (select count(*) from profiles where role = 'admin') <> 2 then
    raise exception 'admin membership is not isolated';
  end if;
  if (select count(*) from chat_rooms where is_public) <> 5 or exists (select 1 from notices) then
    raise exception 'second BRF received legacy content';
  end if;
end $$;

-- The second admin can manage the BRF. Flat numbers and time slots can overlap.
select pg_temp.as_user('10000000-0000-0000-0000-000000000002');
insert into notices (category, title, body, important) values ('general', 'Second BRF notice', 'Only for this association', true);
select (book_slot(local_today() + 10, 2::smallint)).id as second_booking \gset
insert into parking_spaces (label) values ('P1'), ('P2');
update parking_spaces set flat_id = 2660 where label = 'P1';
update parking_spaces set flat_id = 402 where label = 'P2';
select id as second_parking from parking_spaces where label = 'P1' \gset
insert into chat_messages (room_id, sender_id, sender_flat, body)
  select id, auth.uid(), 402, 'Second BRF channel message' from chat_rooms where channel = 'general';
select id as second_message from chat_messages where body = 'Second BRF channel message' \gset

select pg_temp.as_user('10000000-0000-0000-0000-000000000003');
do $$ begin
  if (select array_agg(label) from parking_spaces) is distinct from array['P1'] then
    raise exception 'resident did not see exactly their own parking assignment';
  end if;
  if not exists (select 1 from notifications where kind = 'notice' and body_en = 'Second BRF notice')
     or not exists (select 1 from notifications where kind = 'chat' and body_en like '%Second BRF channel message') then
    raise exception 'missing notification within the BRF';
  end if;
end $$;

select pg_temp.as_user('00000000-0000-0000-0000-000000000402');
do $$ begin
  if (select state from slot_availability(local_today() + 10, local_today() + 10) where slot_id = 2) is distinct from 'free' then
    raise exception 'availability leaked a booking from the second BRF';
  end if;
end $$;
select book_slot(local_today() + 10, 2::smallint);

select pg_temp.as_user('00000000-0000-0000-0000-000000000701');
do $$ begin
  if exists (select 1 from notices where title = 'Second BRF notice')
    or exists (select 1 from parking_spaces)
    or exists (select 1 from chat_messages where body = 'Second BRF channel message')
    or exists (select 1 from notifications where body_en in ('Second BRF notice', 'Flat 402: Second BRF channel message'))
    or exists (select 1 from resident_directory() where flat_id = 2660) then
    raise exception 'data leaked to a different BRF';
  end if;
end $$;
select pg_temp.expect_error(format('select cancel_booking(%L)', :'second_booking'), 'ERR_NOT_FOUND');
select pg_temp.expect_error(format('select delete_message(%L)', :'second_message'), 'ERR_NOT_FOUND');
select pg_temp.expect_error(format('select pin_message(%L, true)', :'second_message'), 'ERR_NOT_FOUND');
update parking_spaces set flat_id = 402 where id = :'second_parking';
select block_room(local_today() + 10, 2::smallint, 'Legacy BRF service');

select pg_temp.as_user('10000000-0000-0000-0000-000000000002');
do $$ begin
  if (select state from slot_availability(local_today() + 10, local_today() + 10) where slot_id = 2) is distinct from 'yours'
     or (select flat_id from parking_spaces where label = 'P1') is distinct from 2660 then
    raise exception 'an admin in a different BRF changed the second BRF';
  end if;
end $$;

-- Cron runs as service_role and applies each BRF's own grace period.
select pg_temp.as_user(null);
select date_trunc('minute', now() at time zone 'Europe/Stockholm') - interval '30 minutes' as test_start \gset
insert into time_slots (brf_id, id, name_en, name_sv, start_time, end_time)
  select id, 99, 'Test', 'Test', :'test_start'::timestamp::time, '24:00' from brfs;
insert into app_settings (brf_id, key, value)
  select id, 'laundry', jsonb_build_object('grace_minutes', case when slug = 'test-brf' then 60 else 5 end) from brfs
  on conflict (brf_id, key) do update set value = excluded.value;
insert into bookings (brf_id, code, flat_id, date, slot_id)
  select id, 'TEST-GRACE', 402, :'test_start'::timestamp::date, 99 from brfs;
set role service_role;
select run_laundry_jobs();
reset role;
do $$ begin
  if (select status from bookings b join brfs a on a.id = b.brf_id where b.code = 'TEST-GRACE' and a.slug = 'test-brf') is distinct from 'active'::booking_status
     or (select status from bookings b join brfs a on a.id = b.brf_id where b.code = 'TEST-GRACE' and a.slug = 'lindgarden') is distinct from 'no_show'::booking_status then
    raise exception 'cron used the wrong BRF grace period';
  end if;
  if (select count(*) from app_settings where key = 'last_job_run') <> 2 then
    raise exception 'cron did not update both BRFs';
  end if;
end $$;

select 'ALL DATABASE TESTS PASSED' as result;
