-- The ledger tables: what a transaction row may hold, the hash chain, and that
-- nobody can change or delete a row, or use the tables beyond their rights.
--
-- Everything runs in one transaction that is rolled back, so nothing is kept.
-- All data is invented. Line codes and agent codes come from the reserved fake
-- ranges; the references are made up.
--
-- Rows are inserted directly, as postgres. That tests the tables themselves:
-- their rules must hold even if upload_batch() has a bug. upload_batch() is
-- tested in file 06, unknown messages in file 07.
--
-- Some helpers below try something, note what happened, and undo it. They undo
-- it by raising the error TT001 and catching it, which rolls back everything
-- since the "begin" of that block.

begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(115);

-- ---------------------------------------------------------------------------
-- Invented data: one owner, two lines, one phone on each
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  ('00000000-0000-4000-8000-00000000000a', 'authenticated', 'authenticated', 'owner-a@example.test', false),
  ('00000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', null, true);

insert into public.owners (id, display_name) values
  ('00000000-0000-4000-8000-00000000000a', 'Owner A');

insert into public.lines (id, owner_id, provider, line_code) values
  ('10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099901'),
  ('10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099902');

insert into public.devices (id, line_id, auth_user_id, status, paired_at) values
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'active', '2026-11-01T00:00:00Z'),
  ('20000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a2', 'active', '2026-11-01T00:00:00Z');

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- A correct row of the given type, on line 2.
create function pg_temp.sample(p_type text) returns jsonb
language sql as $$
  select jsonb_build_object(
    'id', gen_random_uuid(),
    'line_id', '10000000-0000-4000-8000-000000000002',
    'device_id', '20000000-0000-4000-8000-000000000002',
    'provider', 'ecocash',
    'line_code', '099902',
    'reference',
      case when p_type like 'cash_in%' then 'CI'
           when p_type like 'cash_out%' then 'CO'
           when p_type like 'agent%' then 'PP'
           else 'CP' end || '261118.1849.T1000099',
    'type', p_type,
    'currency', 'USD',
    'amount_cents', 3000,
    'net_sent_cents', case when p_type = 'cash_in_remote' then 2900 end,
    'balance_cents', case when p_type <> 'commission_payout' then 82700 end,
    'commission_cents', case when p_type = 'cash_in_present' then 12 end,
    'counterparty',
      case when p_type like 'cash%' then 'customer'
           when p_type like 'agent%' then 'agent'
           else 'none' end,
    'counterparty_agent_code', case when p_type like 'agent%' then '099950' end,
    'reference_time', '2026-11-18T16:49:00Z',
    'sms_time', '2026-11-18T16:49:05Z',
    'received_at', '2026-11-18T16:49:10Z',
    'uploaded_at', '2026-11-18T16:50:00Z');
$$;

-- Adds a sample row with some of its values changed.
create function pg_temp.add_row(p_type text, p_changes jsonb) returns void
language plpgsql as $$
begin
  insert into public.transactions
  select * from jsonb_populate_record(
    null::public.transactions, pg_temp.sample(p_type) || p_changes);
end;
$$;

-- Tries to add a row, always undoes it, and returns the name of the rule that
-- refused it, or 'accepted'.
create function pg_temp.broken_rule(p_type text, p_changes jsonb) returns text
language plpgsql as $$
declare
  v_constraint text;
  v_column     text;
begin
  perform pg_temp.add_row(p_type, p_changes);
  raise exception 'undo' using errcode = 'TT001';
exception
  when sqlstate 'TT001' then
    return 'accepted';
  when others then
    get stacked diagnostics v_constraint = constraint_name, v_column = column_name;
    return coalesce(nullif(v_constraint, ''),
                    'not null: ' || nullif(v_column, ''),
                    sqlstate || ' ' || sqlerrm);
end;
$$;

-- Tampers with line 1 as someone with full database rights could: switches the
-- triggers off and runs p_sql. Returns what the chain check then says, and
-- undoes everything, the switched-off triggers included.
create function pg_temp.verify_after(p_sql text) returns bigint
language plpgsql as $$
declare
  v_result bigint;
begin
  alter table public.transactions disable trigger user;
  execute p_sql;
  v_result := internal.verify_ledger_chain('10000000-0000-4000-8000-000000000001');
  raise exception 'undo' using errcode = 'TT001';
exception when sqlstate 'TT001' then
  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- The hash chain: four rows on line 1
-- ---------------------------------------------------------------------------

-- The session's time zone must not change a hash, so the rows are added in one
-- time zone and checked in another.
set local timezone = 'Africa/Harare';

do $$
begin
  perform pg_temp.add_row('cash_in_remote', '{
    "id": "40000000-0000-4000-8000-000000000001",
    "line_id": "10000000-0000-4000-8000-000000000001",
    "device_id": "20000000-0000-4000-8000-000000000001",
    "line_code": "099901",
    "reference": "CI261118.1849.T1000001",
    "amount_cents": 24000, "net_sent_cents": 23208, "balance_cents": 104000,
    "sms_time": "2026-11-18T18:49:07.123+02:00",
    "received_at": "2026-11-18T18:49:12.000456+02:00"}');
  perform pg_temp.add_row('cash_in_present', '{
    "line_id": "10000000-0000-4000-8000-000000000001",
    "device_id": "20000000-0000-4000-8000-000000000001",
    "line_code": "099901",
    "reference": "CI261118.1849.T1000002"}');
  perform pg_temp.add_row('agent_transfer_sent', '{
    "line_id": "10000000-0000-4000-8000-000000000001",
    "device_id": "20000000-0000-4000-8000-000000000001",
    "line_code": "099901",
    "reference": "PP261118.1849.T1000003"}');
  -- This one arrives with its own place in the chain, which must be ignored.
  perform pg_temp.add_row('commission_payout', jsonb_build_object(
    'line_id', '10000000-0000-4000-8000-000000000001',
    'device_id', '20000000-0000-4000-8000-000000000001',
    'line_code', '099901',
    'reference', 'CP261118.1849.T1000004',
    'seq', 99, 'prev_hash', repeat('a', 64), 'row_hash', repeat('b', 64)));
end;
$$;

reset timezone;

-- The known answer was worked out outside Postgres, as the SHA-256 of this
-- text, written on one line and followed by 64 zeros (the first prev_hash):
--   v1|40000000-0000-4000-8000-000000000001
--   |10000000-0000-4000-8000-000000000001|20000000-0000-4000-8000-000000000001
--   |1|ecocash|099901|CI261118.1849.T1000001|cash_in_remote|USD
--   |24000|23208|104000||customer|
--   |2026-11-18T16:49:00.000000Z|2026-11-18T16:49:07.123000Z
--   |2026-11-18T16:49:12.000456Z|2026-11-18T16:50:00.000000Z|
select is(
  (select row_hash from public.transactions
   where id = '40000000-0000-4000-8000-000000000001'),
  'fdf81cbd6431ebad2321c8cdc49accd2fed080c114a180458ca4697fcb99a84a',
  'the first row has the hash worked out outside Postgres');

select results_eq(
  $$select seq, prev_hash = coalesce(lag(row_hash) over (order by seq), repeat('0', 64))
    from public.transactions
    where line_id = '10000000-0000-4000-8000-000000000001' order by seq$$,
  $$values (1::bigint, true), (2, true), (3, true), (4, true)$$,
  'rows are numbered 1 to 4 and each holds the hash of the row before it');

select is(
  internal.verify_ledger_chain('10000000-0000-4000-8000-000000000001'),
  null::bigint,
  'an untouched chain is whole');
select is(
  internal.verify_ledger_chain('10000000-0000-4000-8000-000000000002'),
  null::bigint,
  'a line with no transactions has a whole chain');

-- Tampering. Line 1 is the only line with rows at this point.
select is(pg_temp.verify_after(t.command), t.expected, t.description)
from (values
  ('update public.transactions set amount_cents = amount_cents + 1 where seq = 2',
   2::bigint, 'a changed amount is found at its row'),
  ('update public.transactions set commission_cents = commission_cents + 1 where seq = 2',
   2, 'a changed commission is found at its row'),
  ($$update public.transactions set counterparty_agent_code = '099951' where seq = 3$$,
   3, 'a changed agent code is found at its row'),
  ($$update public.transactions set uploaded_at = uploaded_at + interval '1 microsecond' where seq = 4$$,
   4, 'a time changed by a microsecond is found at its row'),
  ('update public.transactions set amount_cents = amount_cents + 1 where seq = 2;
    update public.transactions t set row_hash = internal.transaction_row_hash(t) where seq = 2',
   3, 'a changed row given a fresh hash is found at the next row'),
  ('delete from public.transactions where seq = 2',
   3, 'a deleted row is found at the row after it'),
  ('delete from public.transactions where seq = 1',
   2, 'a deleted first row is found at the row after it'),
  ($$delete from public.transactions where seq = 3;
     update public.transactions set prev_hash = (select row_hash from public.transactions where seq = 2) where seq = 4;
     update public.transactions t set row_hash = internal.transaction_row_hash(t) where seq = 4$$,
   4, 'a deleted row is found by its missing number, even when the next row is relinked'),
  ('delete from public.transactions where seq = 4',
   null, 'known limit: deleting the newest row leaves a chain that looks whole')
) as t (command, expected, description);

select is(
  internal.verify_ledger_chain('10000000-0000-4000-8000-000000000001'),
  null::bigint,
  'every tampering above was undone');

-- ---------------------------------------------------------------------------
-- One reference, one row. Each index is hit alone.
-- ---------------------------------------------------------------------------

select is(pg_temp.broken_rule('cash_in_present', t.changes::jsonb), t.expected, t.description)
from (values
  ('{"line_id": "10000000-0000-4000-8000-000000000001", "line_code": "099909", "reference": "CI261118.1849.T1000002"}',
   'transactions_line_id_reference_key',
   'one line cannot hold a reference twice, even after its code was corrected'),
  ('{"line_code": "099901", "reference": "CI261118.1849.T1000002"}',
   'transactions_provider_line_code_reference_key',
   'two lines with one code cannot both hold a reference'),
  ('{"reference": "CI261118.1849.T1000002"}',
   'accepted',
   'two lines with different codes can hold the same reference')
) as t (changes, expected, description);

-- ---------------------------------------------------------------------------
-- What a row may hold. Each bad row breaks one rule, named in "expected".
-- ---------------------------------------------------------------------------

select is(pg_temp.broken_rule(t.type, '{}'), 'accepted', 'a correct row is accepted: ' || t.type)
from (values
  ('cash_in_present'), ('cash_in_remote'), ('cash_out_local'), ('cash_out_diaspora'),
  ('agent_transfer_received'), ('agent_transfer_sent'), ('commission_payout')
) as t (type);

select is(pg_temp.broken_rule(t.type, t.changes::jsonb), t.expected, t.description)
from (values
  -- Amount
  ('cash_in_present', '{"amount_cents": 0}',
   'transactions_amount_cents_range', 'an amount of 0 is refused'),
  ('cash_in_present', '{"amount_cents": 1000000000000}',
   'transactions_amount_cents_range', 'an amount of 10^12 cents is refused'),
  ('cash_in_present', '{"amount_cents": 999999999999}',
   'accepted', 'an amount just below 10^12 cents is accepted'),
  ('cash_in_present', '{"amount_cents": null}',
   'not null: amount_cents', 'a missing amount is refused'),

  -- Reference, type, currency, provider, line code
  ('cash_in_present', '{"reference": "CO261118.1849.T1000099"}',
   'transactions_reference_prefix_matches_type', 'a cash-in with a CO reference is refused'),
  ('commission_payout', '{"reference": "CI261118.1849.T1000099"}',
   'transactions_reference_prefix_matches_type', 'a commission payout with a CI reference is refused'),
  ('cash_in_present', '{"reference": "CI261118.1849.T100009"}',
   'transactions_reference_format', 'a reference that is one digit short is refused'),
  ('cash_in_present', '{"reference": "ci261118.1849.T1000099"}',
   'transactions_reference_format', 'a reference in small letters is refused'),
  ('cash_in_present', '{"reference": "XX261118.1849.T1000099"}',
   'transactions_reference_format', 'a reference with an unknown prefix is refused'),
  ('cash_in_present', '{"type": "unknown", "commission_cents": null}',
   'transactions_type_known', 'an unknown type is refused'),
  ('cash_in_present', '{"currency": "ZWG"}',
   'transactions_currency_known', 'a currency other than USD is refused'),
  ('cash_in_present', '{"provider": "other"}',
   'transactions_provider_known', 'an unknown provider is refused'),
  ('cash_in_present', '{"line_code": "0999"}',
   'transactions_line_code_format', 'a 4-digit line code is refused'),

  -- Net sent
  ('cash_in_remote', '{"net_sent_cents": 3001}',
   'transactions_net_sent_cents_rule', 'net sent above the amount is refused'),
  ('cash_in_remote', '{"net_sent_cents": 3000}',
   'accepted', 'net sent equal to the amount is accepted'),
  ('cash_in_remote', '{"net_sent_cents": 0}',
   'transactions_net_sent_cents_rule', 'net sent of 0 is refused'),
  ('cash_in_remote', '{"net_sent_cents": null}',
   'transactions_net_sent_cents_rule', 'a remote cash-in without net sent is refused'),
  ('cash_in_present', '{"net_sent_cents": 2900}',
   'transactions_net_sent_cents_rule', 'net sent on a present cash-in is refused'),

  -- Balance
  ('cash_out_local', '{"balance_cents": null}',
   'transactions_balance_cents_rule', 'a cash-out without a balance is refused'),
  ('cash_out_local', '{"balance_cents": -1}',
   'transactions_balance_cents_rule', 'a balance below 0 is refused'),
  ('cash_out_local', '{"balance_cents": 0}',
   'accepted', 'a balance of 0 is accepted'),
  ('cash_out_local', '{"balance_cents": 1000000000000}',
   'transactions_balance_cents_rule', 'a balance of 10^12 cents is refused'),
  ('commission_payout', '{"balance_cents": 82700}',
   'transactions_balance_cents_rule', 'a balance on a commission payout is refused'),

  -- Commission
  ('cash_out_local', '{"commission_cents": 12}',
   'transactions_commission_cents_rule', 'commission on a cash-out is refused'),
  ('cash_in_present', '{"commission_cents": -1}',
   'transactions_commission_cents_rule', 'commission below 0 is refused'),
  ('cash_in_present', '{"commission_cents": 0}',
   'accepted', 'commission of 0 is accepted'),
  ('cash_in_present', '{"commission_cents": null}',
   'transactions_commission_cents_rule', 'a present cash-in without commission is refused'),
  ('cash_in_present', '{"commission_cents": 1000000000000}',
   'transactions_commission_cents_rule', 'commission of 10^12 cents is refused'),

  -- The other side
  ('cash_in_present', '{"counterparty": "agent"}',
   'transactions_counterparty_matches_type', 'a cash-in with an agent is refused'),
  ('agent_transfer_sent', '{"counterparty": "customer"}',
   'transactions_counterparty_matches_type', 'an agent transfer with a customer is refused'),
  ('commission_payout', '{"counterparty": "customer"}',
   'transactions_counterparty_matches_type', 'a commission payout with a customer is refused'),
  ('cash_in_present', '{"counterparty_agent_code": "099950"}',
   'transactions_counterparty_agent_code_rule', 'an agent code on a cash-in is refused'),
  ('agent_transfer_sent', '{"counterparty_agent_code": null}',
   'transactions_counterparty_agent_code_rule', 'an agent transfer without an agent code is refused'),
  ('agent_transfer_sent', '{"counterparty_agent_code": "0999"}',
   'transactions_counterparty_agent_code_rule', 'a 4-digit agent code is refused'),
  ('agent_transfer_sent', '{"counterparty_agent_code": "099900000"}',
   'transactions_counterparty_agent_code_rule', 'a 9-digit agent code is refused'),
  ('agent_transfer_sent', '{"counterparty_agent_code": "09990"}',
   'accepted', 'a 5-digit agent code is accepted'),
  ('agent_transfer_sent', '{"counterparty_agent_code": "09990000"}',
   'accepted', 'an 8-digit agent code is accepted'),
  ('agent_transfer_sent', '{"counterparty_agent_code": "09995A"}',
   'transactions_counterparty_agent_code_rule', 'an agent code with a letter is refused'),

  -- Times. The reference is Zimbabwe time, two hours ahead of UTC.
  ('cash_in_present', '{"reference_time": "2026-11-18T18:49:00Z"}',
   'transactions_reference_time_matches', 'a reference time that differs from the reference is refused'),
  ('cash_in_present', '{"reference": "CI261118.0030.T1000099", "reference_time": "2026-11-17T22:30:00Z"}',
   'accepted', 'a reference at 00:30 is the previous day in UTC'),
  ('cash_in_present', '{"reference": "CI261118.0030.T1000099", "reference_time": "2026-11-18T00:30:00Z"}',
   'transactions_reference_time_matches', 'a reference at 00:30 is not 00:30 UTC'),
  ('cash_in_present', '{"reference": "CI261332.1849.T1000099"}',
   'transactions_reference_time_matches', 'a reference with a date that does not exist is refused'),
  ('cash_in_present', '{"reference": "CI261118.2400.T1000099", "reference_time": "2026-11-18T22:00:00Z"}',
   'transactions_reference_time_matches', 'a reference at 24:00 is refused, as the parser refuses it'),
  ('cash_in_present', '{"reference_time": "2026-11-18T16:49:30Z"}',
   'transactions_reference_time_matches', 'a reference time with seconds is refused'),
  ('cash_in_present', '{"reference_time": "2126-11-18T16:49:00Z"}',
   'transactions_reference_time_matches', 'a reference time in another century is refused'),
  ('cash_in_present', '{"uploaded_at": null}',
   'not null: uploaded_at', 'a missing upload time is refused')
) as t (type, changes, expected, description);

-- Every row tried on line 2 so far was refused or undone.
do $$ begin perform pg_temp.add_row('cash_in_present', '{}'); end; $$;
select results_eq(
  $$select seq, prev_hash from public.transactions
    where line_id = '10000000-0000-4000-8000-000000000002'$$,
  $$values (1::bigint, repeat('0', 64))$$,
  'line 2 has its own chain, and refused rows left no gap');
select results_eq(
  $$select internal.verify_ledger_chain('10000000-0000-4000-8000-000000000001'),
           internal.verify_ledger_chain('10000000-0000-4000-8000-000000000002')$$,
  $$values (null::bigint, null::bigint)$$,
  'with rows on two lines, each chain is checked alone');
select throws_ok(
  $$alter table public.transactions disable trigger user;
    insert into public.transactions
    select * from jsonb_populate_record(null::public.transactions,
      pg_temp.sample('cash_in_present') || jsonb_build_object(
        'reference', 'CI261118.1849.T1000098', 'seq', 1,
        'prev_hash', repeat('0', 64), 'row_hash', repeat('1', 64)))$$,
  '23505', null,
  'a line cannot hold the same number twice, even without the trigger');

-- ---------------------------------------------------------------------------
-- Conflicts: one row per line, reference and set of differing fields
-- ---------------------------------------------------------------------------

insert into public.ledger_conflicts
  (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
values
  ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'CI261118.1849.T1000001',
   '40000000-0000-4000-8000-000000000001', '{amount_cents}', now());

select throws_ok(
  $$insert into public.ledger_conflicts
      (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'CI261118.1849.T1000001',
            '40000000-0000-4000-8000-000000000001', '{amount_cents}', now())$$,
  '23505', null,
  'the same conflict cannot be recorded twice');
select lives_ok(
  $$insert into public.ledger_conflicts
      (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'CI261118.1849.T1000001',
            '40000000-0000-4000-8000-000000000001', '{amount_cents,balance_cents}', now())$$,
  'a conflict in other fields is a new row');
select throws_ok(
  $$insert into public.ledger_conflicts
      (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'CI261118.1849.T1000001',
            '40000000-0000-4000-8000-000000000001', '{}', now())$$,
  '23514', null,
  'a conflict that names no field is refused');
select throws_ok(
  $$insert into public.ledger_conflicts
      (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'CI261118.1849.T1000001',
            '40000000-0000-4000-8000-000000000001', '{24000}', now())$$,
  '23514', null,
  'a conflict can hold only field names, never a value');

-- When another line holds the reference, the conflict says only that. Naming
-- the figures that differ would tell this line about the other one's.
select throws_ok(
  $$insert into public.ledger_conflicts
      (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'CI261118.1849.T1000001',
            '40000000-0000-4000-8000-000000000001', '{line_id,amount_cents}', now())$$,
  '23514', null,
  'a conflict with another line names no figure');
select lives_ok(
  $$insert into public.ledger_conflicts
      (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'CI261118.1849.T1000001',
            '40000000-0000-4000-8000-000000000001', '{line_id}', now())$$,
  'a conflict with a row on another line names only line_id');

-- No free text fits in a conflict or an alert, so no SMS text can end up there.
select throws_ok(
  $$insert into public.ledger_conflicts
      (line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001', 'some text',
            '40000000-0000-4000-8000-000000000001', '{amount_cents}', now())$$,
  '23514', null,
  'a conflict cannot hold free text as its reference');
select throws_ok(
  $$insert into public.support_alerts (kind, fingerprint, line_count, first_seen_at, created_at)
    values ('unknown_format_spread', 'W USD 99.99', 2, now(), now())$$,
  '23514', null,
  'an alert cannot hold a skeleton as its fingerprint');

-- ---------------------------------------------------------------------------
-- Append-only, for postgres too
-- ---------------------------------------------------------------------------

insert into public.unknown_messages
  (line_id, device_id, client_item_id, skeleton, sms_time, received_at, uploaded_at)
values
  ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
   '50000000-0000-4000-8000-000000000001', 'W USD 99.99', now(), now(), now());

-- "cascade", because Postgres otherwise refuses to truncate a table that
-- another table points to, before any trigger runs. It also truncates
-- ledger_conflicts, whose own trigger could hide a missing one on
-- transactions, so the second truncate switches that trigger off first.
select throws_ok(t.command, 'P0001', 'append_only', 'postgres is refused: ' || t.command)
from (values
  ('update public.transactions set amount_cents = amount_cents'),
  ('delete from public.transactions'),
  ('truncate public.transactions cascade'),
  ('alter table public.ledger_conflicts disable trigger user; truncate public.transactions cascade'),
  ('update public.unknown_messages set balance_cents = balance_cents'),
  ('delete from public.unknown_messages'),
  ('truncate public.unknown_messages'),
  ('update public.ledger_conflicts set reference = reference'),
  ('delete from public.ledger_conflicts'),
  ('truncate public.ledger_conflicts')
) as t (command);

select results_eq(
  $$select (select count(*) from public.transactions),
           (select count(*) from public.unknown_messages),
           (select count(*) from public.ledger_conflicts)$$,
  $$values (5::bigint, 1::bigint, 3::bigint)$$,
  'every row is still there');

-- The API roles have no right to change anything, so they are stopped earlier.
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select throws_ok(t.command, '42501', null, 'the owner is refused: ' || t.command)
from (values
  ('update public.transactions set amount_cents = 1'),
  ('delete from public.transactions'),
  ('truncate public.transactions cascade'),
  ('update public.unknown_messages set balance_cents = 1'),
  ('delete from public.unknown_messages'),
  ('truncate public.unknown_messages'),
  ('update public.ledger_conflicts set reference = null'),
  ('delete from public.ledger_conflicts'),
  ('truncate public.ledger_conflicts')
) as t (command);

reset role;
set local request.jwt.claims = '{"role":"service_role"}';
set local role service_role;
select throws_ok(t.command, '42501', null, 'the server key is refused: ' || t.command)
from (values
  ('update public.transactions set amount_cents = 1'),
  ('delete from public.transactions'),
  ('truncate public.transactions cascade'),
  ('update public.unknown_messages set balance_cents = 1'),
  ('delete from public.unknown_messages'),
  ('truncate public.unknown_messages'),
  ('update public.ledger_conflicts set reference = null'),
  ('delete from public.ledger_conflicts'),
  ('truncate public.ledger_conflicts')
) as t (command);
reset role;

-- ---------------------------------------------------------------------------
-- Rights, read from the database's own catalog. File 04 already checks every
-- table for row-level security and for rights held by anon. collate "default"
-- is explained there.
-- ---------------------------------------------------------------------------

select results_eq(
  $$select c.relname::text collate "default", a.privilege_type
    from pg_class c, aclexplode(c.relacl) a
    where c.relnamespace = 'public'::regnamespace
      and c.relname in ('transactions', 'unknown_messages', 'ledger_conflicts', 'support_alerts')
      and a.grantee = 'authenticated'::regrole
    order by 1, 2$$,
  $$values ('transactions'::text, 'SELECT'::text), ('unknown_messages', 'SELECT')$$,
  'signed-in users can only read, and hold nothing on support_alerts');
select results_eq(
  $$select c.relname::text collate "default", a.privilege_type,
           string_agg(t.attname::text, ',' order by t.attname::text)
             collate "default"
    from pg_class c
    join pg_attribute t on t.attrelid = c.oid,
         aclexplode(t.attacl) a
    where c.relnamespace = 'public'::regnamespace
      and c.relname in ('transactions', 'unknown_messages', 'ledger_conflicts', 'support_alerts')
      and a.grantee = 'authenticated'::regrole
    group by 1, 2 order by 1, 2$$,
  $$values ('ledger_conflicts'::text, 'SELECT'::text,
            'detected_at,device_id,differing_fields,id,line_id,reference'::text)$$,
  'conflicts are read by column, without existing_transaction_id');
select is_empty(
  $$select c.relname, a.privilege_type
    from pg_class c, aclexplode(c.relacl) a
    where c.relnamespace = 'public'::regnamespace
      and c.relname in ('transactions', 'unknown_messages', 'ledger_conflicts', 'support_alerts')
      and a.grantee = 'service_role'::regrole$$,
  'the server key holds no right on the four ledger tables');
select results_eq(
  $$select p.proname::text collate "default" from pg_proc p
    where p.pronamespace = 'internal'::regnamespace
      and has_function_privilege('authenticated', p.oid, 'EXECUTE')
    order by 1$$,
  array['has_device', 'owns_line'],
  'signed-in users can run no ledger helper, the chain check included');
-- File 04 checks this for security-definer functions only. The ledger's
-- triggers and helpers are not, but upload_batch() runs them with its rights.
select is_empty(
  $$select p.oid::regprocedure from pg_proc p
    where p.pronamespace in ('public'::regnamespace, 'internal'::regnamespace)
      and not ('search_path=""' = any (coalesce(p.proconfig, '{}')))$$,
  'every function in public and internal has an empty search_path');

select * from finish();

rollback;
