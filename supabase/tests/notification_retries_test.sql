\set ON_ERROR_STOP on
set client_min_messages = warning;

-- Keep the existing rules fixtures and isolate the queue test's eligible deliveries.
update notification_deliveries set status = 'skipped' where status = 'queued';
update notification_preferences set quiet_hours = false;
insert into notifications (id, brf_id, user_id, kind, title_en, title_sv)
select '30000000-0000-0000-0000-000000000001'::uuid, brf_id, id, 'notice', 'Test email', 'Test e-post'
from profiles where email = 'erik@test.se'
union all
select '30000000-0000-0000-0000-000000000002', brf_id, id, 'notice', 'Test push', 'Test push'
from profiles where email = 'second@test.se';
insert into notification_deliveries (id, brf_id, notification_id, channel, next_attempt_at)
select '31000000-0000-0000-0000-000000000001', brf_id, id, 'email', now() - interval '1 minute'
from notifications where id = '30000000-0000-0000-0000-000000000001';
insert into notification_deliveries (id, brf_id, notification_id, channel)
select '31000000-0000-0000-0000-000000000002', brf_id, id, 'push'
from notifications where id = '30000000-0000-0000-0000-000000000002';

-- The connection keeps its claim transaction open while the second worker claims.
select dblink_connect('worker', :'connection');
select dblink_exec('worker', 'begin');
select dblink_exec('worker', 'set role service_role');
select claim_token as old_token from dblink('worker',
  'select claim_token from claim_notification_delivery()'
) as claimed(claim_token uuid) \gset
set role service_role;
do $$
declare d notification_deliveries;
begin
  select * into d from claim_notification_delivery();
  if d.id is distinct from '31000000-0000-0000-0000-000000000002'::uuid then
    raise exception 'overlapping deliveries were not claimed independently';
  end if;
  if not record_notification_push_result(d.id, d.claim_token, '32000000-0000-0000-0000-000000000001', 'sent') then
    raise exception 'push progress not recorded';
  end if;
  if finish_notification_delivery(d.id, d.claim_token, 'queued', 'Transitory') is distinct from 'queued'::delivery_status then
    raise exception 'push was not rescheduled';
  end if;
  if exists (select 1 from claim_notification_delivery()) then raise exception 'backoff ignored'; end if;
end $$;
reset role;
select started from dblink('worker', format(
  'select start_notification_email(%L, %L)', '31000000-0000-0000-0000-000000000001', :'old_token'
)) as email(started boolean);
select dblink_exec('worker', 'commit');
select dblink_disconnect('worker');

-- Reclaim an expired lease, fence the former worker, and stop after the third attempt.
update notification_deliveries set claim_expires_at = now() - interval '1 second'
where id = '31000000-0000-0000-0000-000000000001';
set role service_role;
select claim_token as new_token, attempts as new_attempts from claim_notification_delivery() \gset
select set_config('brf_test.old_token', :'old_token', false);
select set_config('brf_test.new_token', :'new_token', false);
select set_config('brf_test.attempts', :'new_attempts', false);
do $$
declare delivery_id uuid := '31000000-0000-0000-0000-000000000001';
begin
  if current_setting('brf_test.attempts')::int <> 2 then raise exception 'lease expiry did not consume an attempt'; end if;
  if finish_notification_delivery(delivery_id, current_setting('brf_test.old_token')::uuid, 'sent') is not null then
    raise exception 'expired lease could finish a newer claim';
  end if;
  if finish_notification_delivery(delivery_id, current_setting('brf_test.new_token')::uuid, 'queued') is distinct from 'queued'::delivery_status then
    raise exception 'email was not rescheduled';
  end if;
end $$;
reset role;
update notification_deliveries set next_attempt_at = now() - interval '1 second'
where id = '31000000-0000-0000-0000-000000000001';
set role service_role;
do $$
declare d notification_deliveries;
begin
  select * into d from claim_notification_delivery();
  if d.attempts is distinct from 3::smallint or d.first_attempt_at is null then
    raise exception 'expected the third attempt with the original email retry window';
  end if;
  if finish_notification_delivery(d.id, d.claim_token, 'queued') is distinct from 'failed'::delivery_status then
    raise exception 'retry count not bounded';
  end if;
end $$;
reset role;

-- Admin retries are tenant-scoped and leave successful device results intact.
update notification_deliveries set status = 'failed'
where id = '31000000-0000-0000-0000-000000000002';
select pg_temp.as_user('00000000-0000-0000-0000-000000000701');
select pg_temp.expect_error($q$select retry_notification_delivery('31000000-0000-0000-0000-000000000002')$q$, 'ERR_NOT_FOUND');
select pg_temp.expect_error($q$select claim_notification_delivery()$q$, 'permission denied');
select pg_temp.expect_error($q$update notification_deliveries set status = 'sent'$q$, 'permission denied');
select pg_temp.as_user('10000000-0000-0000-0000-000000000002');
select retry_notification_delivery('31000000-0000-0000-0000-000000000002');
do $$ begin
  if not exists (
    select 1 from notification_deliveries where id = '31000000-0000-0000-0000-000000000002'
      and status = 'queued' and attempts = 0 and push_results ->> '32000000-0000-0000-0000-000000000001' = 'sent'
  ) then raise exception 'manual retry duplicated completed push work'; end if;
end $$;

select pg_temp.as_user(null);
update notification_deliveries set first_attempt_at = now() - interval '24 hours'
where id = '31000000-0000-0000-0000-000000000001';
select pg_temp.as_user('00000000-0000-0000-0000-000000000701');
select pg_temp.expect_error($q$select retry_notification_delivery('31000000-0000-0000-0000-000000000001')$q$, 'ERR_DELIVERY_EXPIRED');
select pg_temp.as_user(null);
select 'NOTIFICATION RETRY TESTS PASSED' as result;
