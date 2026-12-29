-- The transaction ledger, 3 of 3: upload_batch(), the one function that writes
-- to the ledger, and its helpers.
--
-- A phone sends its device id and a list of at most 200 items. The answer has
-- one result per item, in the same order:
--   {"index": 0, "client_item_id": "...", "result": "stored"}
-- result is stored, duplicate, conflict or rejected. A rejected item also has
-- a reason: bad_format, before_pairing, after_end or future_time.
--
-- An error that fails the whole batch stores nothing: not_allowed,
-- bad_request, batch_too_large, upload_window_closed, or upload_failed for
-- anything unexpected. The phone may send the same batch again: what was
-- already stored comes back as a duplicate.
--
-- An item, with every key present and no others (optional values as null):
--   transaction   kind, client_item_id, type, currency, amount_cents,
--                 net_sent_cents, balance_cents, commission_cents, reference,
--                 counterparty, counterparty_agent_code, sms_time, received_at
--   unknown       kind, client_item_id, skeleton, balance_cents, sms_time,
--                 received_at
-- The line, provider, line code and reference time are never taken from the
-- phone.
--
-- Inside this file an item is rejected by raising the error UB001 with the
-- reason as its message. The block around the item catches it, which also
-- undoes anything the item had written. It never leaves upload_batch().

-- ---------------------------------------------------------------------------
-- Reading one value. A value of the wrong JSON type or form is rejected; null
-- stays null, and the table decides whether null is allowed there.
-- ---------------------------------------------------------------------------

create function internal.item_text(p_item jsonb, p_key text) returns text
language plpgsql immutable set search_path = ''
as $$
begin
  if jsonb_typeof(p_item -> p_key) not in ('string', 'null') then
    raise exception 'bad_format' using errcode = 'UB001';
  end if;
  return p_item ->> p_key;
end;
$$;

-- Whole cents, 0 or more and below 10^12. The digits are checked as text,
-- because Postgres would silently round 100.5 to a whole number.
create function internal.item_cents(p_item jsonb, p_key text) returns bigint
language plpgsql immutable set search_path = ''
as $$
begin
  if jsonb_typeof(p_item -> p_key) = 'null' then
    return null;
  end if;
  if jsonb_typeof(p_item -> p_key) <> 'number' or (p_item ->> p_key) !~ '^[0-9]{1,12}$' then
    raise exception 'bad_format' using errcode = 'UB001';
  end if;
  return (p_item ->> p_key)::bigint;
end;
$$;

-- A UTC time such as 2026-11-18T16:49:07.123Z, never null. The form is checked
-- first, because Postgres would also accept words like "now".
create function internal.item_time(p_item jsonb, p_key text) returns timestamptz
language plpgsql stable set search_path = ''
as $$
declare
  v_text text := internal.item_text(p_item, p_key);
begin
  if v_text is null
     or v_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?Z$' then
    raise exception 'bad_format' using errcode = 'UB001';
  end if;
  return v_text::timestamptz;
end;
$$;

-- ---------------------------------------------------------------------------
-- The time rules. p_time is the reference time of a transaction, or the SMS
-- time of an unknown message. Pairing and ending count by the whole minute,
-- because a reference holds no seconds.
-- ---------------------------------------------------------------------------

create function internal.check_item_times(
  p_device public.devices, p_now timestamptz,
  p_time timestamptz, p_sms_time timestamptz, p_received_at timestamptz
) returns void
language plpgsql stable set search_path = ''
as $$
begin
  if p_time < date_trunc('minute', p_device.paired_at) then
    raise exception 'before_pairing' using errcode = 'UB001';
  end if;
  -- An active phone has no ended_at. The comparison is then null, not true.
  if p_time >= date_trunc('minute', p_device.ended_at) + interval '1 minute' then
    raise exception 'after_end' using errcode = 'UB001';
  end if;
  if greatest(p_time, p_sms_time, p_received_at) > p_now + interval '5 minutes' then
    raise exception 'future_time' using errcode = 'UB001';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Storing one item. In both functions the insert comes before the time rules.
-- The table then judges the whole format first, so a time answer, which the
-- phone may try again later, never hides a fault that time will not cure. A
-- time rule that fails undoes the insert.
-- ---------------------------------------------------------------------------

create function internal.store_transaction(
  p_item jsonb, p_device public.devices, p_provider text, p_line_code text, p_now timestamptz
) returns text
language plpgsql volatile set search_path = ''
as $$
declare
  c_keys constant text[] := array[
    'kind', 'client_item_id', 'type', 'currency', 'amount_cents', 'net_sent_cents',
    'balance_cents', 'commission_cents', 'reference', 'counterparty',
    'counterparty_agent_code', 'sms_time', 'received_at'];
  v_sent      public.transactions;
  v_existing  public.transactions;
  v_is_stored boolean;
  v_fields    text[];
begin
  if not (p_item ?& c_keys) or (p_item - c_keys) <> '{}'::jsonb then
    raise exception 'bad_format' using errcode = 'UB001';
  end if;

  v_sent.id                      := gen_random_uuid();
  v_sent.line_id                 := p_device.line_id;
  v_sent.device_id               := p_device.id;
  v_sent.provider                := p_provider;
  v_sent.line_code               := p_line_code;
  v_sent.reference               := internal.item_text(p_item, 'reference');
  v_sent.type                    := internal.item_text(p_item, 'type');
  v_sent.currency                := internal.item_text(p_item, 'currency');
  v_sent.amount_cents            := internal.item_cents(p_item, 'amount_cents');
  v_sent.net_sent_cents          := internal.item_cents(p_item, 'net_sent_cents');
  v_sent.balance_cents           := internal.item_cents(p_item, 'balance_cents');
  v_sent.commission_cents        := internal.item_cents(p_item, 'commission_cents');
  v_sent.counterparty            := internal.item_text(p_item, 'counterparty');
  v_sent.counterparty_agent_code := internal.item_text(p_item, 'counterparty_agent_code');
  v_sent.sms_time                := internal.item_time(p_item, 'sms_time');
  v_sent.received_at             := internal.item_time(p_item, 'received_at');
  v_sent.uploaded_at             := p_now;

  -- CI261118.1849.T1000001 is 18:49 on 18 November 2026 in Zimbabwe. A
  -- reference in another form, or a date that does not exist, fails here or at
  -- the table's own checks.
  v_sent.reference_time := make_timestamp(
      2000 + substr(v_sent.reference, 3, 2)::integer,
      substr(v_sent.reference, 5, 2)::integer,
      substr(v_sent.reference, 7, 2)::integer,
      substr(v_sent.reference, 10, 2)::integer,
      substr(v_sent.reference, 12, 2)::integer,
      0) at time zone 'Africa/Harare';

  -- seq and the two hashes are filled in by the table's trigger. No index is
  -- named after "on conflict": a clash on seq would mean something is broken,
  -- and must not pass for a duplicate. It ends at the "internal_error" below.
  insert into public.transactions values (v_sent.*) on conflict do nothing;
  v_is_stored := found;

  perform internal.check_item_times(
    p_device, p_now, v_sent.reference_time, v_sent.sms_time, v_sent.received_at);
  if v_is_stored then
    return 'stored';
  end if;

  -- The reference is known. This line's own row comes first: after a corrected
  -- line code, another line can hold the same reference too.
  select t.* into v_existing from public.transactions t
  where t.line_id = v_sent.line_id and t.reference = v_sent.reference;
  if found then
    -- In alphabetical order, so the same difference is always the same list.
    v_fields := array_remove(array[
      case when v_existing.amount_cents is distinct from v_sent.amount_cents then 'amount_cents' end,
      case when v_existing.balance_cents is distinct from v_sent.balance_cents then 'balance_cents' end,
      case when v_existing.commission_cents is distinct from v_sent.commission_cents then 'commission_cents' end,
      case when v_existing.counterparty is distinct from v_sent.counterparty then 'counterparty' end,
      case when v_existing.counterparty_agent_code is distinct from v_sent.counterparty_agent_code then 'counterparty_agent_code' end,
      case when v_existing.currency is distinct from v_sent.currency then 'currency' end,
      case when v_existing.net_sent_cents is distinct from v_sent.net_sent_cents then 'net_sent_cents' end,
      case when v_existing.type is distinct from v_sent.type then 'type' end
    ], null);
    if cardinality(v_fields) = 0 then
      return 'duplicate';
    end if;
  else
    -- Another line with this code holds it, perhaps another owner's. Its
    -- figures are never compared, and the answer is the same whatever they are.
    select t.* into v_existing from public.transactions t
    where t.provider = v_sent.provider
      and t.line_code = v_sent.line_code
      and t.reference = v_sent.reference;
    if not found then
      raise exception 'no row holds this reference' using errcode = 'internal_error';
    end if;
    v_fields := array['line_id'];
  end if;

  -- The same conflict sent again adds no second row.
  insert into public.ledger_conflicts
    (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
  values
    (v_sent.line_id, v_sent.device_id, v_sent.reference, v_existing.id, v_fields, p_now)
  on conflict on constraint ledger_conflicts_one_per_difference do nothing;
  return 'conflict';
end;
$$;

create function internal.store_unknown_message(
  p_item jsonb, p_device public.devices, p_now timestamptz
) returns text
language plpgsql volatile set search_path = ''
as $$
declare
  c_keys constant text[] := array[
    'kind', 'client_item_id', 'skeleton', 'balance_cents', 'sms_time', 'received_at'];
  v_skeleton    text;
  v_sms_time    timestamptz;
  v_received_at timestamptz;
  v_is_stored   boolean;
begin
  if not (p_item ?& c_keys) or (p_item - c_keys) <> '{}'::jsonb then
    raise exception 'bad_format' using errcode = 'UB001';
  end if;

  v_skeleton    := internal.item_text(p_item, 'skeleton');
  v_sms_time    := internal.item_time(p_item, 'sms_time');
  v_received_at := internal.item_time(p_item, 'received_at');

  -- The table checks the length too, but only after it has worked out the
  -- fingerprint, and a very long text must not get that far.
  if char_length(v_skeleton) > 505 then
    raise exception 'bad_format' using errcode = 'UB001';
  end if;

  insert into public.unknown_messages
    (line_id, device_id, client_item_id, skeleton, balance_cents,
     sms_time, received_at, uploaded_at)
  values
    (p_device.line_id, p_device.id, (p_item ->> 'client_item_id')::uuid, v_skeleton,
     internal.item_cents(p_item, 'balance_cents'), v_sms_time, v_received_at, p_now)
  on conflict on constraint unknown_messages_line_id_client_item_id_key do nothing;
  v_is_stored := found;

  perform internal.check_item_times(p_device, p_now, v_sms_time, v_sms_time, v_received_at);
  return case when v_is_stored then 'stored' else 'duplicate' end;
end;
$$;

-- ---------------------------------------------------------------------------
-- upload_batch
--
-- It takes every lock before the first item, always in one order: the line,
-- the line's code, then the fingerprints from the lowest number up. Two
-- batches can then wait for each other but never deadlock. The unique indexes
-- still decide what is already stored.
-- ---------------------------------------------------------------------------

create function public.upload_batch(p_device_id uuid, p_items jsonb) returns jsonb
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_caller         uuid := auth.uid();
  v_line_id        uuid;
  v_provider       text;
  v_line_code      text;
  v_device         public.devices;
  v_lock_key       bigint;
  v_now            timestamptz;
  v_item           jsonb;
  v_position       bigint;
  v_client_item_id text;
  v_result         text;
  v_reason         text;
  v_answer         jsonb := '[]';
begin
  -- "No such device" and "not yours" are one error. This only finds the line
  -- to lock; the device is judged after the lock.
  if v_caller is null then
    raise exception 'not_allowed';
  end if;
  select d.line_id into v_line_id
  from public.devices d
  where d.id = p_device_id and d.auth_user_id = v_caller;
  if not found then
    raise exception 'not_allowed';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array' then
    raise exception 'bad_request';
  end if;
  if jsonb_array_length(p_items) > 200 then
    raise exception 'batch_too_large';
  end if;

  -- Pairing, unpairing, archiving and correcting the line code all change the
  -- line or lock it first, so none of them can happen until this batch ends.
  select l.provider, l.line_code into v_provider, v_line_code
  from public.lines l where l.id = v_line_id
  for no key update;
  select d.* into v_device from public.devices d where d.id = p_device_id;

  -- An archived line and a new line can share a code but not a line row. The
  -- text in front keeps this lock apart from the fingerprint locks.
  perform pg_advisory_xact_lock(
    hashtextextended('line_code:' || v_provider || ':' || v_line_code, 0));

  -- The same key as in internal.alert_on_format_spread(). Only for skeletons
  -- the table would accept (keep these two conditions the same as its checks);
  -- the rest are rejected below, each on its own.
  for v_lock_key in
    select distinct hashtextextended(internal.skeleton_fingerprint(a.item ->> 'skeleton'), 0) as lock_key
    from jsonb_array_elements(p_items) as a (item)
    where a.item ->> 'kind' = 'unknown'
      and jsonb_typeof(a.item -> 'skeleton') = 'string'
      and char_length(a.item ->> 'skeleton') <= 505
      and a.item ->> 'skeleton' ~ '^[A-Za-z9 .,:;/()+%&''"?-]*(\[cut\])?$'
    order by lock_key
  loop
    perform pg_advisory_xact_lock(v_lock_key);
  end loop;

  -- The real clock, after the waiting. One time for the whole batch.
  v_now := clock_timestamp();
  if v_device.status <> 'active' and v_now > v_device.ended_at + interval '7 days' then
    raise exception 'upload_window_closed';
  end if;

  for v_item, v_position in
    select a.item, a.n
    from jsonb_array_elements(p_items) with ordinality as a (item, n)
    order by a.n
  loop
    v_result := 'rejected';
    v_reason := null;
    -- Sent back exactly as it came, but only when it is a uuid.
    v_client_item_id := case
      when jsonb_typeof(v_item -> 'client_item_id') = 'string'
       and v_item ->> 'client_item_id' ~* '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
      then v_item ->> 'client_item_id'
    end;

    -- A block with its own "exception" part is a savepoint: an error undoes
    -- this item only, and the others go on.
    begin
      if v_client_item_id is null then
        raise exception 'bad_format' using errcode = 'UB001';
      elsif v_item ->> 'kind' = 'transaction' then
        v_result := internal.store_transaction(v_item, v_device, v_provider, v_line_code, v_now);
      elsif v_item ->> 'kind' = 'unknown' then
        v_result := internal.store_unknown_message(v_item, v_device, v_now);
      else
        raise exception 'bad_format' using errcode = 'UB001';
      end if;
    exception
      when sqlstate 'UB001' then
        v_reason := sqlerrm;
      -- Only errors that a bad value causes. If every error counted as a bad
      -- item, a full disk would make the phone give up a good transaction.
      when check_violation or not_null_violation or invalid_text_representation
           or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
        v_reason := 'bad_format';
    end;

    v_answer := v_answer || jsonb_build_array(
      jsonb_build_object(
        'index', v_position - 1,
        'client_item_id', v_client_item_id,
        'result', v_result)
      || case when v_reason is null then '{}'::jsonb
              else jsonb_build_object('reason', v_reason) end);
  end loop;
  return v_answer;

exception
  -- The four errors named above go to the phone as they are. Any other error
  -- could carry a row's figures in its text, also one with the same code,
  -- P0001: it is Postgres's default for a plain "raise exception". Then the
  -- phone gets only a name, and the log only Postgres's own error code.
  when raise_exception then
    if sqlerrm in ('not_allowed', 'bad_request', 'batch_too_large', 'upload_window_closed') then
      raise;
    end if;
    raise log 'upload_batch failed: %', sqlstate;
    raise exception 'upload_failed';
  when others then
    raise log 'upload_batch failed: %', sqlstate;
    raise exception 'upload_failed';
end;
$$;

-- ---------------------------------------------------------------------------
-- Who may call them
-- ---------------------------------------------------------------------------

revoke all on function
  internal.item_text(jsonb, text), internal.item_cents(jsonb, text), internal.item_time(jsonb, text),
  internal.check_item_times(public.devices, timestamptz, timestamptz, timestamptz, timestamptz),
  internal.store_transaction(jsonb, public.devices, text, text, timestamptz),
  internal.store_unknown_message(jsonb, public.devices, timestamptz),
  public.upload_batch(uuid, jsonb)
  from public, anon, authenticated, service_role;
grant execute on function public.upload_batch(uuid, jsonb) to authenticated;
