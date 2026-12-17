\set ON_ERROR_STOP on
set client_min_messages = warning;
create extension dblink;

select dblink_connect('first', :'connection');
select dblink_connect('second', :'connection');
select dblink_connect('other_brf', :'connection');
select dblink_exec('first', 'set statement_timeout = ''10s''');
select dblink_exec('second', 'set statement_timeout = ''10s''');
select dblink_exec('other_brf', 'set statement_timeout = ''10s''');

-- Synchronize on the actual blocked transaction instead of relying on a delay.
create function pg_temp.wait_for_lock(p_pid integer)
returns void language plpgsql as $$
declare v_until timestamptz := clock_timestamp() + interval '5 seconds';
begin
  loop
    if exists (select 1 from pg_locks where pid = p_pid and not granted) then return; end if;
    if clock_timestamp() > v_until then raise exception 'concurrent session did not wait for a lock'; end if;
    perform pg_sleep(0.01);
  end loop;
end;
$$;

create function pg_temp.expect_async_error(p_connection text, p_error text)
returns void language plpgsql as $$
begin
  perform id from dblink_get_result(p_connection, false) as rejected(id uuid);
  if strpos(dblink_error_message(p_connection), p_error) = 0 then
    raise exception 'expected %, got %', p_error, dblink_error_message(p_connection);
  end if;
  perform id from dblink_get_result(p_connection, false) as drained(id uuid);
end;
$$;

insert into auth.users (id, email, raw_user_meta_data) values
 ('20000000-0000-0000-0000-000000000103', 'race-one@test.se', '{"flat_id":"103"}'),
 ('20000000-0000-0000-0000-000000000104', 'race-two@test.se', '{"flat_id":"104"}');
update profiles set status = 'active' where email in ('race-one@test.se', 'race-two@test.se');

select pid as second_pid from dblink('second', 'select pg_backend_pid()') as session(pid integer) \gset
select dblink_exec('first', 'set role authenticated');
select dblink_exec('second', 'set role authenticated');
select dblink_exec('other_brf', 'set role authenticated');
select dblink_exec('first', 'set request.jwt.claim.sub = ''20000000-0000-0000-0000-000000000103''');
select dblink_exec('second', 'set request.jwt.claim.sub = ''20000000-0000-0000-0000-000000000104''');
select dblink_exec('other_brf', 'set request.jwt.claim.sub = ''10000000-0000-0000-0000-000000000002''');

-- Competing attempts on the same BRF slot must produce exactly one booking.
-- The same slot in the other BRF remains bookable before the first transaction commits.
select date_trunc('week', local_today() + 21)::date as slot_day \gset
select dblink_exec('first', 'begin');
select id from dblink('first', format('select (book_slot(%L, 1::smallint)).id', :'slot_day')) as booking(id uuid);
select dblink_send_query('second', format('select (book_slot(%L, 1::smallint)).id', :'slot_day'));
select pg_temp.wait_for_lock(:second_pid);
select id from dblink('other_brf', format('select (book_slot(%L, 1::smallint)).id', :'slot_day')) as booking(id uuid);
select dblink_exec('first', 'commit');
select pg_temp.expect_async_error('second', 'ERR_TAKEN');

-- One flat with its final weekly booking available cannot reserve two different days.
update app_settings set value = value || '{"per_week":1}'::jsonb
where key = 'laundry' and brf_id = (select id from brfs where slug = 'lindgarden');
select date_trunc('week', local_today() + 28)::date as week_start \gset
select dblink_exec('second', 'set request.jwt.claim.sub = ''20000000-0000-0000-0000-000000000103''');
select dblink_exec('first', 'begin');
select id from dblink('first', format('select (book_slot(%L, 1::smallint)).id', :'week_start')) as booking(id uuid);
select dblink_send_query('second', format('select (book_slot(%L::date + 1, 2::smallint)).id', :'week_start'));
select pg_temp.wait_for_lock(:second_pid);
select dblink_exec('first', 'commit');
select pg_temp.expect_async_error('second', 'ERR_WEEK_LIMIT');

-- A maintenance closure and a new booking cannot pass each other.
select dblink_exec('first', 'set request.jwt.claim.sub = ''00000000-0000-0000-0000-000000000701''');
select dblink_exec('second', 'set request.jwt.claim.sub = ''20000000-0000-0000-0000-000000000104''');
select dblink_exec('first', 'begin');
select id from dblink('first', format('select (block_room(%L::date + 2, null, ''Test maintenance'')).id', :'week_start')) as block(id uuid);
select dblink_send_query('second', format('select (book_slot(%L::date + 2, 1::smallint)).id', :'week_start'));
select pg_temp.wait_for_lock(:second_pid);
select dblink_exec('first', 'commit');
select pg_temp.expect_async_error('second', 'ERR_CLOSED');

select dblink_disconnect('first');
select dblink_disconnect('second');
select dblink_disconnect('other_brf');
select 'CONCURRENT BOOKING TESTS PASSED' as result;
