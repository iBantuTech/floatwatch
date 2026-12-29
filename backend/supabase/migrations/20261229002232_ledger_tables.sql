-- The transaction ledger, 1 of 3: the tables, their triggers and the helpers.
--
--   transactions       one row per EcoCash transaction, linked into a chain
--   unknown_messages   masked skeletons of messages the parser did not know
--   ledger_conflicts   a known reference sent again with different figures
--   support_alerts     one unknown format seen on two or more lines
--
-- The first three are append-only for everyone. No table has a column for SMS
-- text, a customer name or a customer number.
--
-- This file gives nobody any access. Then:
--   ledger_policies    lets owners read the rows of their own lines
--   upload_batch       adds the one function that writes here
--
-- Money is whole cents, always below 10^12. Times are UTC.

-- ---------------------------------------------------------------------------
-- The fingerprint of a skeleton: the same for one wording, whatever the
-- amounts and names in it. Every run of digits, with its thousands commas,
-- becomes one 9. Then every run of W words, joined by single spaces, hyphens
-- or apostrophes, becomes one W. \m and \M are the start and end of a word, so
-- the W of "WAS" is never touched.
--
-- "Immutable" promises the same answer for the same text for ever, which the
-- generated column below needs. convert_to() is only marked stable, because it
-- can depend on the encoding; here the encoding is fixed.
--
-- To change this rule, write a migration that also drops and adds the column
-- unknown_messages.fingerprint. Replacing the function alone leaves every
-- stored fingerprint as it was.
-- ---------------------------------------------------------------------------

create function internal.skeleton_fingerprint(p_skeleton text) returns text
language sql immutable set search_path = ''
as $$
  select encode(sha256(convert_to(
    regexp_replace(
      regexp_replace(p_skeleton, '9+(,9+)*', '9', 'g'),
      '\mW\M([ ''-]\mW\M)*', 'W', 'g'),
    'UTF8')), 'hex');
$$;

-- ---------------------------------------------------------------------------
-- Transactions
-- ---------------------------------------------------------------------------

create table public.transactions (
  id                      uuid        not null default gen_random_uuid(),
  line_id                 uuid        not null,
  device_id               uuid        not null,  -- the pairing that uploaded it
  seq                     bigint      not null,  -- 1, 2, 3 ... per line, in upload order; set by a trigger
  -- As they were at upload. A line's code can be corrected later.
  provider                text        not null,
  line_code               text        not null,
  reference               text        not null,
  type                    text        not null,  -- the parser's wire names
  currency                text        not null,
  amount_cents            bigint      not null,
  net_sent_cents          bigint,
  balance_cents           bigint,
  commission_cents        bigint,
  counterparty            text        not null,
  counterparty_agent_code text,
  reference_time          timestamptz not null,  -- the date and time inside the reference
  sms_time                timestamptz not null,  -- from the phone
  received_at             timestamptz not null,  -- from the phone
  -- No default on purpose. It must be the real clock, read after the locks.
  uploaded_at             timestamptz not null,
  prev_hash               text        not null,  -- set by a trigger
  row_hash                text        not null,  -- set by a trigger

  constraint transactions_pkey primary key (id),
  constraint transactions_line_id_fkey
    foreign key (line_id) references public.lines (id) on delete restrict,
  constraint transactions_device_id_fkey
    foreign key (device_id) references public.devices (id) on delete restrict,

  -- One reference, one row: on one line, and also on one line code, so that an
  -- archived line and a new line with its code can never both hold it.
  constraint transactions_line_id_reference_key unique (line_id, reference),
  constraint transactions_provider_line_code_reference_key unique (provider, line_code, reference),
  constraint transactions_line_id_seq_key unique (line_id, seq),

  constraint transactions_provider_known check (provider in ('ecocash')),
  constraint transactions_line_code_format check (line_code ~ '^[0-9]{5,8}$'),
  constraint transactions_reference_format
    check (reference ~ '^(CI|CO|PP|CP)[0-9]{6}\.[0-9]{4}\.T[0-9]{7}$'),
  constraint transactions_type_known check (type in (
    'cash_in_present', 'cash_in_remote', 'cash_out_local', 'cash_out_diaspora',
    'agent_transfer_received', 'agent_transfer_sent', 'commission_payout')),
  constraint transactions_currency_known check (currency in ('USD')),

  -- In these two, an unknown type gives null, which a check lets through.
  -- transactions_type_known is then the one that refuses it.
  constraint transactions_reference_prefix_matches_type check (
    left(reference, 2) = case
      when type in ('cash_in_present', 'cash_in_remote') then 'CI'
      when type in ('cash_out_local', 'cash_out_diaspora') then 'CO'
      when type in ('agent_transfer_received', 'agent_transfer_sent') then 'PP'
      when type = 'commission_payout' then 'CP'
    end),
  constraint transactions_counterparty_matches_type check (
    counterparty = case
      when type in ('cash_in_present', 'cash_in_remote', 'cash_out_local', 'cash_out_diaspora') then 'customer'
      when type in ('agent_transfer_received', 'agent_transfer_sent') then 'agent'
      when type = 'commission_payout' then 'none'
    end),

  constraint transactions_amount_cents_range
    check (amount_cents > 0 and amount_cents < 1000000000000),
  -- "is not null" is needed in the next four: without it a missing value gives
  -- null, and a check lets null through.
  constraint transactions_net_sent_cents_rule check (
    case when type = 'cash_in_remote'
      then net_sent_cents is not null and net_sent_cents > 0 and net_sent_cents <= amount_cents
      else net_sent_cents is null
    end),
  constraint transactions_balance_cents_rule check (
    case when type = 'commission_payout'
      then balance_cents is null
      else balance_cents is not null and balance_cents >= 0 and balance_cents < 1000000000000
    end),
  constraint transactions_commission_cents_rule check (
    case when type = 'cash_in_present'
      then commission_cents is not null and commission_cents >= 0 and commission_cents < 1000000000000
      else commission_cents is null
    end),
  constraint transactions_counterparty_agent_code_rule check (
    case when type in ('agent_transfer_received', 'agent_transfer_sent')
      then counterparty_agent_code is not null and counterparty_agent_code ~ '^[0-9]{5,8}$'
      else counterparty_agent_code is null
    end),

  -- Written out in Zimbabwe time, the reference time must give back exactly the
  -- reference's own date and time. A date that does not exist never can.
  constraint transactions_reference_time_matches check (
    to_char(reference_time at time zone 'Africa/Harare', 'YYYYMMDD.HH24MI.SS.US')
      = '20' || substr(reference, 3, 11) || '.00.000000'),

  constraint transactions_seq_positive check (seq > 0),
  constraint transactions_prev_hash_format check (prev_hash ~ '^[0-9a-f]{64}$'),
  constraint transactions_row_hash_format check (row_hash ~ '^[0-9a-f]{64}$')
);

-- ---------------------------------------------------------------------------
-- Unknown messages
-- ---------------------------------------------------------------------------

create table public.unknown_messages (
  id             uuid        not null default gen_random_uuid(),
  line_id        uuid        not null,
  device_id      uuid        not null,
  client_item_id uuid        not null,  -- made by the phone, so a retry is recognised
  skeleton       text        not null,
  -- Worked out by the database, and nobody can write it.
  fingerprint    text        not null generated always as (internal.skeleton_fingerprint(skeleton)) stored,
  balance_cents  bigint,                -- unverified: it could be another wallet's
  sms_time       timestamptz not null,
  received_at    timestamptz not null,
  uploaded_at    timestamptz not null,  -- no default, as in transactions

  constraint unknown_messages_pkey primary key (id),
  constraint unknown_messages_line_id_fkey
    foreign key (line_id) references public.lines (id) on delete restrict,
  constraint unknown_messages_device_id_fkey
    foreign key (device_id) references public.devices (id) on delete restrict,
  constraint unknown_messages_line_id_client_item_id_key unique (line_id, client_item_id),

  -- A second lock behind the phone's masking: only what maskSkeleton() can
  -- produce. 9 is the only digit, so a real number cannot be stored. The length
  -- has its own check because Postgres allows a repeat of at most 255.
  constraint unknown_messages_skeleton_length check (char_length(skeleton) <= 505),
  constraint unknown_messages_skeleton_characters
    check (skeleton ~ '^[A-Za-z9 .,:;/()+%&''"?-]*(\[cut\])?$'),
  constraint unknown_messages_balance_cents_range
    check (balance_cents >= 0 and balance_cents < 1000000000000)
);

-- The alert looks a fingerprint up on every new message, while uploads wait.
create index unknown_messages_fingerprint_idx
  on public.unknown_messages (fingerprint, uploaded_at);

-- ---------------------------------------------------------------------------
-- Conflicts: names of fields only, never their values
-- ---------------------------------------------------------------------------

create table public.ledger_conflicts (
  id                      uuid        not null default gen_random_uuid(),
  line_id                 uuid        not null,  -- the line that sent it
  device_id               uuid        not null,
  reference               text        not null,
  existing_transaction_id uuid        not null,  -- can be another owner's; owners may not read it
  differing_fields        text[]      not null,  -- sorted by the function that writes it
  detected_at             timestamptz not null,

  constraint ledger_conflicts_pkey primary key (id),
  constraint ledger_conflicts_line_id_fkey
    foreign key (line_id) references public.lines (id) on delete restrict,
  constraint ledger_conflicts_device_id_fkey
    foreign key (device_id) references public.devices (id) on delete restrict,
  constraint ledger_conflicts_existing_transaction_id_fkey
    foreign key (existing_transaction_id) references public.transactions (id) on delete restrict,

  -- A conflict sent again adds no second row.
  constraint ledger_conflicts_one_per_difference unique (line_id, reference, differing_fields),

  constraint ledger_conflicts_reference_format
    check (reference ~ '^(CI|CO|PP|CP)[0-9]{6}\.[0-9]{4}\.T[0-9]{7}$'),
  -- {line_id} means another line holds the reference. It stands alone, because
  -- naming a figure would tell this line about the other line's.
  constraint ledger_conflicts_differing_fields_valid check (
    differing_fields = array['line_id']
    or (cardinality(differing_fields) > 0
        and differing_fields <@ array[
          'type', 'currency', 'amount_cents', 'net_sent_cents', 'balance_cents',
          'commission_cents', 'counterparty', 'counterparty_agent_code']))
);

-- ---------------------------------------------------------------------------
-- Support alerts: they name a format, never a line, an owner or a skeleton
-- ---------------------------------------------------------------------------

create table public.support_alerts (
  id            uuid        not null default gen_random_uuid(),
  kind          text        not null,
  fingerprint   text        not null,
  line_count    integer     not null,  -- when the alert was raised
  first_seen_at timestamptz not null,
  created_at    timestamptz not null,

  constraint support_alerts_pkey primary key (id),
  constraint support_alerts_kind_known check (kind in ('unknown_format_spread')),
  constraint support_alerts_fingerprint_format check (fingerprint ~ '^[0-9a-f]{64}$'),
  constraint support_alerts_line_count_positive check (line_count > 0)
);

create index support_alerts_fingerprint_idx
  on public.support_alerts (fingerprint, created_at);

-- ---------------------------------------------------------------------------
-- The hash chain. Each row's hash covers the row and the hash of the row
-- before it, so a changed, added or removed row breaks the chain from there.
--
-- The canonical text, version 1, is one line:
--   v1|id|line_id|device_id|seq|provider|line_code|reference|type|currency|
--   amount_cents|net_sent_cents|balance_cents|commission_cents|counterparty|
--   counterparty_agent_code|reference_time|sms_time|received_at|uploaded_at|
--   prev_hash
-- Null is an empty field. Times are UTC with microseconds, for example
-- 2026-11-18T16:49:00.000000Z. No field can contain "|". The hash is SHA-256
-- of the text in UTF-8, as 64 hex characters. A line's first prev_hash is 64
-- zeros.
--
-- Known limits: this is not a signature. Someone with full database rights
-- could rebuild a whole chain, and removing the newest rows leaves a chain
-- that still looks whole.
-- ---------------------------------------------------------------------------

create function internal.transaction_row_hash(p_row public.transactions) returns text
language sql stable set search_path = ''
as $$
  -- array_to_string with '' keeps nulls as empty fields; concat_ws would drop
  -- them, and two different rows could then give one text.
  select encode(sha256(convert_to(array_to_string(array[
    'v1',
    p_row.id::text,
    p_row.line_id::text,
    p_row.device_id::text,
    p_row.seq::text,
    p_row.provider,
    p_row.line_code,
    p_row.reference,
    p_row.type,
    p_row.currency,
    p_row.amount_cents::text,
    p_row.net_sent_cents::text,
    p_row.balance_cents::text,
    p_row.commission_cents::text,
    p_row.counterparty,
    p_row.counterparty_agent_code,
    to_char(p_row.reference_time at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    to_char(p_row.sms_time at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    to_char(p_row.received_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    to_char(p_row.uploaded_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"'),
    p_row.prev_hash
  ], '|', ''), 'UTF8')), 'hex');
$$;

-- Runs before every insert. It locks the line first, so two inserts on one
-- line take turns and the second sees the first's row. upload_batch() already
-- holds that lock; taking it again costs nothing. A seq or hash that came with
-- the row is replaced.
create function internal.link_transaction() returns trigger
language plpgsql set search_path = ''
as $$
declare
  v_last_seq  bigint;
  v_last_hash text;
begin
  perform 1 from public.lines l where l.id = new.line_id for no key update;

  select t.seq, t.row_hash into v_last_seq, v_last_hash
  from public.transactions t
  where t.line_id = new.line_id
  order by t.seq desc
  limit 1;

  new.seq := coalesce(v_last_seq, 0) + 1;
  new.prev_hash := coalesce(v_last_hash, repeat('0', 64));
  new.row_hash := internal.transaction_row_hash(new);
  return new;
end;
$$;

create trigger transactions_link before insert on public.transactions
  for each row execute function internal.link_transaction();

-- The first seq whose number, link or hash is wrong, or null when the line's
-- chain is whole. A line without transactions has a whole chain.
create function internal.verify_ledger_chain(p_line_id uuid) returns bigint
language sql stable set search_path = ''
as $$
  select min(c.seq)
  from (
    select t.seq, t.prev_hash, t.row_hash,
           internal.transaction_row_hash(t) as expected_hash,
           row_number() over by_seq as expected_seq,
           coalesce(lag(t.row_hash) over by_seq, repeat('0', 64)) as expected_prev_hash
    from public.transactions t
    where t.line_id = p_line_id
    window by_seq as (order by t.seq)
  ) c
  where c.seq <> c.expected_seq
     or c.prev_hash <> c.expected_prev_hash
     or c.row_hash <> c.expected_hash;
$$;

-- ---------------------------------------------------------------------------
-- Append-only. Taking away rights would not stop the tables' owner, postgres,
-- so triggers refuse every change. A retention rule will one day replace them
-- on purpose, in its own migration. support_alerts has none: alerts will get a
-- "handled" state.
-- ---------------------------------------------------------------------------

create function internal.refuse_change() returns trigger
language plpgsql set search_path = ''
as $$
begin
  raise exception 'append_only';
end;
$$;

create trigger transactions_append_only before update or delete on public.transactions
  for each row execute function internal.refuse_change();
create trigger transactions_no_truncate before truncate on public.transactions
  for each statement execute function internal.refuse_change();

create trigger unknown_messages_append_only before update or delete on public.unknown_messages
  for each row execute function internal.refuse_change();
create trigger unknown_messages_no_truncate before truncate on public.unknown_messages
  for each statement execute function internal.refuse_change();

create trigger ledger_conflicts_append_only before update or delete on public.ledger_conflicts
  for each row execute function internal.refuse_change();
create trigger ledger_conflicts_no_truncate before truncate on public.ledger_conflicts
  for each statement execute function internal.refuse_change();

-- ---------------------------------------------------------------------------
-- The alert: one format on two or more lines means EcoCash probably changed
-- its wording, not that one message was odd.
-- ---------------------------------------------------------------------------

create function internal.alert_on_format_spread() returns trigger
language plpgsql set search_path = ''
as $$
declare
  c_window    constant interval := interval '24 hours';
  c_min_lines constant integer  := 2;
  v_now        timestamptz;
  v_line_count integer;
  v_first_seen timestamptz;
begin
  -- An advisory lock is a lock on a number instead of a row; it ends with the
  -- transaction. Two lines that upload one new format at the same moment take
  -- turns here, so the second sees the first's message and one alert is made.
  -- upload_batch() already holds this lock, taken in a fixed order.
  perform pg_advisory_xact_lock(hashtextextended(new.fingerprint, 0));
  v_now := clock_timestamp();

  if exists (
    select 1 from public.support_alerts a
    where a.kind = 'unknown_format_spread'
      and a.fingerprint = new.fingerprint
      and a.created_at > v_now - c_window
  ) then
    return null;
  end if;

  -- Counted by upload time. The SMS time comes from the phone, and a phone
  -- that was offline sends old messages late.
  select count(distinct u.line_id), min(u.uploaded_at) into v_line_count, v_first_seen
  from public.unknown_messages u
  where u.fingerprint = new.fingerprint
    and u.uploaded_at > v_now - c_window;

  if v_line_count >= c_min_lines then
    insert into public.support_alerts (kind, fingerprint, line_count, first_seen_at, created_at)
    values ('unknown_format_spread', new.fingerprint, v_line_count, v_first_seen, v_now);
  end if;
  return null;
end;
$$;

create trigger unknown_messages_alert after insert on public.unknown_messages
  for each row execute function internal.alert_on_format_spread();

-- ---------------------------------------------------------------------------
-- Close everything. Supabase grants new tables to the API roles by default,
-- and Postgres lets every role run a new function.
-- ---------------------------------------------------------------------------

alter table public.transactions     enable row level security;
alter table public.unknown_messages enable row level security;
alter table public.ledger_conflicts enable row level security;
alter table public.support_alerts   enable row level security;

revoke all on table
  public.transactions, public.unknown_messages, public.ledger_conflicts, public.support_alerts
  from public, anon, authenticated, service_role;

revoke all on function
  internal.skeleton_fingerprint(text), internal.transaction_row_hash(public.transactions),
  internal.link_transaction(), internal.verify_ledger_chain(uuid),
  internal.refuse_change(), internal.alert_on_format_spread()
  from public, anon, authenticated, service_role;
