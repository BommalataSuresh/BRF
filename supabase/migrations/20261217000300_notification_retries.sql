alter table public.notification_deliveries
  add column next_attempt_at timestamptz not null default now(),
  add column first_attempt_at timestamptz,
  add column claim_token uuid,
  add column claim_expires_at timestamptz,
  add column push_results jsonb not null default '{}';

create index notification_deliveries_due_idx on public.notification_deliveries (next_attempt_at, created_at, id)
  where status = 'queued';

-- Claims expire after the worker's maximum run time. SKIP LOCKED allows overlapping
-- invocations to work on different deliveries without sending the same delivery.
create function public.claim_notification_delivery()
returns setof public.notification_deliveries language plpgsql security definer set search_path = public as $$
declare
  v_now timestamptz := clock_timestamp();
  v_hour int := extract(hour from v_now at time zone 'Europe/Stockholm');
begin
  with expired as (
    select id from public.notification_deliveries
    where status = 'queued' and coalesce(claim_expires_at, '-infinity') <= v_now
      and (attempts >= 3 or (channel = 'email' and first_attempt_at <= v_now - interval '23 hours'))
    order by next_attempt_at, created_at, id
    limit 25 for update skip locked
  )
  update public.notification_deliveries d set
    status = 'failed', claim_token = null, claim_expires_at = null,
    error = case when d.attempts >= 3 then 'Delivery retry limit reached' else 'Email retry window expired' end
  from expired where d.id = expired.id;

  return query
    with due as (
      select d.id from public.notification_deliveries d
      join public.notifications n on n.id = d.notification_id and n.brf_id = d.brf_id
      left join public.notification_preferences p on p.user_id = n.user_id and p.brf_id = n.brf_id
      where d.status = 'queued' and d.next_attempt_at <= v_now
        and coalesce(d.claim_expires_at, '-infinity') <= v_now and d.attempts < 3
        and (d.channel <> 'email' or d.first_attempt_at is null or d.first_attempt_at > v_now - interval '23 hours')
        and (d.channel <> 'push' or not coalesce(p.quiet_hours, true) or v_hour between 7 and 21)
      order by d.next_attempt_at, d.created_at, d.id
      limit 1 for update of d skip locked
    )
    update public.notification_deliveries d set
      claim_token = gen_random_uuid(), claim_expires_at = v_now + interval '3 minutes',
      attempts = d.attempts + 1
    from due where d.id = due.id returning d.*;
end;
$$;

-- Start the email deduplication window only when the worker is ready to call Resend.
create function public.start_notification_email(p_id uuid, p_token uuid)
returns boolean language sql security definer set search_path = public as $$
  with started as (
    update public.notification_deliveries set first_attempt_at = coalesce(first_attempt_at, clock_timestamp())
    where id = p_id and claim_token = p_token and claim_expires_at > clock_timestamp()
      and status = 'queued' and channel = 'email'
      and (first_attempt_at is null or first_attempt_at > clock_timestamp() - interval '23 hours')
    returning id
  )
  select exists (select 1 from started);
$$;

create function public.record_notification_push_result(p_id uuid, p_token uuid, p_subscription uuid, p_result text)
returns boolean language sql security definer set search_path = public as $$
  with recorded as (
    update public.notification_deliveries
    set push_results = push_results || jsonb_build_object(p_subscription::text, p_result)
    where id = p_id and claim_token = p_token and claim_expires_at > clock_timestamp()
      and status = 'queued' and channel = 'push' and p_result in ('sent', 'gone', 'failed')
    returning id
  )
  select exists (select 1 from recorded);
$$;

create function public.finish_notification_delivery(p_id uuid, p_token uuid, p_outcome public.delivery_status, p_error text default null)
returns public.delivery_status language sql security definer set search_path = public as $$
  update public.notification_deliveries set
    status = case when p_outcome = 'queued' and attempts >= 3 then 'failed'::public.delivery_status else p_outcome end,
    next_attempt_at = case when p_outcome = 'queued' and attempts < 3
      then clock_timestamp() + case when attempts = 1 then interval '5 minutes' else interval '15 minutes' end
      else next_attempt_at end,
    claim_token = null, claim_expires_at = null,
    sent_at = case when p_outcome = 'sent' then clock_timestamp() else null end,
    error = left(p_error, 300)
  where id = p_id and claim_token = p_token and claim_expires_at > clock_timestamp() and status = 'queued'
  returning status;
$$;

drop policy deliveries_retry on public.notification_deliveries;
revoke update (status, attempts, error) on public.notification_deliveries from authenticated;

create function public.retry_notification_delivery(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_delivery public.notification_deliveries;
begin
  if not public.has_admin('notifications') then raise exception 'ERR_FORBIDDEN'; end if;
  select * into v_delivery from public.notification_deliveries
  where id = p_id and brf_id = public.my_brf() and status in ('failed', 'skipped') and claim_token is null
  for update;
  if not found then raise exception 'ERR_NOT_FOUND'; end if;
  if v_delivery.channel = 'email' and v_delivery.first_attempt_at <= clock_timestamp() - interval '23 hours' then
    raise exception 'ERR_DELIVERY_EXPIRED';
  end if;
  update public.notification_deliveries
  set status = 'queued', error = null, attempts = 0, next_attempt_at = clock_timestamp(),
      push_results = (
        select coalesce(jsonb_object_agg(key, value), '{}')
        from jsonb_each_text(v_delivery.push_results) where value <> 'failed'
      )
  where id = v_delivery.id;
end;
$$;

revoke execute on function public.claim_notification_delivery(), public.start_notification_email(uuid, uuid),
  public.record_notification_push_result(uuid, uuid, uuid, text),
  public.finish_notification_delivery(uuid, uuid, public.delivery_status, text),
  public.retry_notification_delivery(uuid) from public, anon, authenticated;
grant execute on function public.claim_notification_delivery(), public.start_notification_email(uuid, uuid),
  public.record_notification_push_result(uuid, uuid, uuid, text),
  public.finish_notification_delivery(uuid, uuid, public.delivery_status, text) to service_role;
grant execute on function public.retry_notification_delivery(uuid) to authenticated;
