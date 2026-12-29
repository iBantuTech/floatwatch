-- upload_batch(): who may send, which items are kept, and what the phone is
-- told about each one.
--
-- Everything runs in one transaction that is rolled back, so nothing is kept.
-- All data is invented. Line codes and agent codes come from the reserved fake
-- ranges; the references are made up.
--
-- Times: now() stands still for the whole transaction, but upload_batch() reads
-- the real clock. So the phones' own times are set below, references are built
-- from those, and checks close to the real clock leave some seconds of margin.
-- A change of minute while this file runs cannot fail a test.
--
-- One connection cannot show two uploads waiting for each other. The race
-- script does that.

begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(123);

-- ---------------------------------------------------------------------------
-- Invented data
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  ('00000000-0000-4000-8000-00000000000a', 'authenticated', 'authenticated', 'owner-a@example.test', false),
  ('00000000-0000-4000-8000-00000000000b', 'authenticated', 'authenticated', 'owner-b@example.test', false),
  ('00000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a3', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a4', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a5', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a6', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a7', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000b1', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000b2', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000b3', 'authenticated', 'authenticated', null, true);

insert into public.owners (id, display_name) values
  ('00000000-0000-4000-8000-00000000000a', 'Owner A'),
  ('00000000-0000-4000-8000-00000000000b', 'Owner B');

-- Line 5 was archived an hour ago, and owner B registered its code as line 6.
insert into public.lines (id, owner_id, provider, line_code, archived_at) values
  ('10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099901', null),
  ('10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099902', null),
  ('10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099903', null),
  ('10000000-0000-4000-8000-000000000004', '00000000-0000-4000-8000-00000000000b', 'ecocash', '099904', null),
  ('10000000-0000-4000-8000-000000000005', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099905', date_trunc('minute', now()) - interval '1 hour' + interval '10 seconds'),
  ('10000000-0000-4000-8000-000000000006', '00000000-0000-4000-8000-00000000000b', 'ecocash', '099905', null),
  ('10000000-0000-4000-8000-000000000007', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099907', null),
  ('10000000-0000-4000-8000-000000000008', '00000000-0000-4000-8000-00000000000b', 'ecocash', '099908', null);

-- Phone aN or bN, its device row and its line. Pairing and ending fall inside
-- a minute, at 30 seconds, so a test can tell the minute from the exact time.
insert into public.devices (id, line_id, auth_user_id, status, paired_at, ended_at) values
  -- a1: active on line 1, and earlier on line 3
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'active',
   date_trunc('minute', now()) - interval '4 days' + interval '30 seconds', null),
  ('20000000-0000-4000-8000-000000000011', '10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000000a1', 'unpaired',
   now() - interval '6 days', now() - interval '5 days'),
  -- a2: replaced by a3 on line 2, a day ago
  ('20000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a2', 'replaced',
   now() - interval '10 days', date_trunc('minute', now()) - interval '1 day' + interval '30 seconds'),
  ('20000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a3', 'active',
   date_trunc('minute', now()) - interval '1 day' + interval '30 seconds', null),
  -- a4 ended a minute less than 7 days ago, a5 a second more
  ('20000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000000a4', 'unpaired',
   now() - interval '20 days', now() - interval '7 days' + interval '1 minute'),
  ('20000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000000a5', 'replaced',
   now() - interval '20 days', now() - interval '7 days' - interval '1 second'),
  -- a6 ended when line 5 was archived; b2 was paired with line 6 in the same minute
  ('20000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000005', '00000000-0000-4000-8000-0000000000a6', 'unpaired',
   now() - interval '10 days', date_trunc('minute', now()) - interval '1 hour' + interval '10 seconds'),
  ('20000000-0000-4000-8000-0000000000b2', '10000000-0000-4000-8000-000000000006', '00000000-0000-4000-8000-0000000000b2', 'active',
   date_trunc('minute', now()) - interval '1 hour' + interval '40 seconds', null),
  -- a7 on line 7, b1 on line 4, b3 on line 8
  ('20000000-0000-4000-8000-000000000007', '10000000-0000-4000-8000-000000000007', '00000000-0000-4000-8000-0000000000a7', 'active', now() - interval '10 days', null),
  ('20000000-0000-4000-8000-0000000000b1', '10000000-0000-4000-8000-000000000004', '00000000-0000-4000-8000-0000000000b1', 'active', now() - interval '10 days', null),
  ('20000000-0000-4000-8000-0000000000b3', '10000000-0000-4000-8000-000000000008', '00000000-0000-4000-8000-0000000000b3', 'active', now() - interval '10 days', null);

-- ---------------------------------------------------------------------------
-- Helpers. Users and devices are named by the last two characters of their id.
-- ---------------------------------------------------------------------------

-- A time as the phone sends it.
create function pg_temp.iso(p_time timestamptz) returns text
language sql as $$
  select to_char(p_time at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"');
$$;

-- A reference for the minute p_time falls in. Number 1 gives T1000001.
create function pg_temp.ref(p_prefix text, p_time timestamptz, p_number int) returns text
language sql as $$
  select p_prefix || to_char(p_time at time zone 'Africa/Harare', 'YYMMDD.HH24MI')
         || '.T' || (1000000 + p_number);
$$;

-- A correct transaction item, with some of its values changed.
create function pg_temp.txn(
  p_type text, p_time timestamptz, p_number int, p_changes jsonb default '{}'
) returns jsonb
language sql as $$
  select jsonb_build_object(
    'kind', 'transaction',
    'client_item_id', gen_random_uuid(),
    'type', p_type,
    'currency', 'USD',
    'amount_cents', 3000,
    'net_sent_cents', case when p_type = 'cash_in_remote' then 2900 end,
    'balance_cents', case when p_type <> 'commission_payout' then 82700 end,
    'commission_cents', case when p_type = 'cash_in_present' then 12 end,
    'reference', pg_temp.ref(
      case when p_type like 'cash_in%' then 'CI'
           when p_type like 'cash_out%' then 'CO'
           when p_type like 'agent%' then 'PP'
           else 'CP' end, p_time, p_number),
    'counterparty',
      case when p_type like 'cash%' then 'customer'
           when p_type like 'agent%' then 'agent'
           else 'none' end,
    'counterparty_agent_code', case when p_type like 'agent%' then '099950' end,
    'sms_time', pg_temp.iso(now() - interval '1 hour'),
    'received_at', pg_temp.iso(now() - interval '1 hour')) || p_changes;
$$;

-- A correct unknown-message item, with some of its values changed.
create function pg_temp.unknown(p_sms_time timestamptz, p_changes jsonb default '{}') returns jsonb
language sql as $$
  select jsonb_build_object(
    'kind', 'unknown',
    'client_item_id', gen_random_uuid(),
    'skeleton', 'W USD 99.99',
    'balance_cents', null,
    'sms_time', pg_temp.iso(p_sms_time),
    'received_at', pg_temp.iso(now() - interval '1 hour')) || p_changes;
$$;

-- Calls upload_batch() as the given user, with the role the API uses.
create function pg_temp.upload(p_user text, p_device text, p_items jsonb) returns jsonb
language plpgsql as $$
declare
  v_answer jsonb;
begin
  perform set_config('request.jwt.claims', jsonb_build_object(
    'sub', '00000000-0000-4000-8000-0000000000' || p_user,
    'role', 'authenticated',
    'is_anonymous', p_user is distinct from '0a')::text, true);
  set local role authenticated;
  v_answer := public.upload_batch(
    ('20000000-0000-4000-8000-0000000000' || p_device)::uuid, p_items);
  reset role;
  return v_answer;
end;
$$;

-- The same, with the answer shortened to one word per item, in answer order:
-- 'stored,duplicate,rejected:bad_format'.
create function pg_temp.send(p_user text, p_device text, p_items jsonb) returns text
language plpgsql as $$
declare
  v_answer jsonb := pg_temp.upload(p_user, p_device, p_items);
begin
  return (
    select string_agg((a.item ->> 'result') || coalesce(':' || (a.item ->> 'reason'), ''), ','
                      order by a.position)
    from jsonb_array_elements(v_answer) with ordinality as a (item, position));
end;
$$;

-- Runs p_sql, which must fail, and returns everything the error says.
create function pg_temp.error_of(p_sql text) returns text
language plpgsql as $$
declare
  v_detail text;
  v_hint   text;
begin
  execute p_sql;
  return 'no error';
exception when others then
  get stacked diagnostics v_detail = pg_exception_detail, v_hint = pg_exception_hint;
  return format('%s message=%s detail=%s hint=%s', sqlstate, sqlerrm, v_detail, v_hint);
end;
$$;

-- ---------------------------------------------------------------------------
-- Who may upload
-- ---------------------------------------------------------------------------

select throws_ok(t.command, 'P0001', t.error, t.description)
from (values
  ($$select pg_temp.upload('0a', '01', '[]')$$, 'not_allowed',
   'an owner cannot upload, even for a phone of their own line'),
  ($$select pg_temp.upload('a1', 'b1', '[]')$$, 'not_allowed',
   'A''s phone cannot use the device id of B''s phone'),
  ($$select pg_temp.upload('b1', '01', '[]')$$, 'not_allowed',
   'B''s phone cannot use the device id of A''s phone'),
  ($$select pg_temp.upload('a1', 'ff', '[]')$$, 'not_allowed',
   'a device that does not exist gives the same error'),
  ($$select pg_temp.upload('a1', null, '[]')$$, 'not_allowed',
   'a missing device id gives the same error'),
  ($$select pg_temp.upload(null, '01', '[]')$$, 'not_allowed',
   'with no user id in the token, the upload is refused'),
  ($$select pg_temp.upload('a5', '05', jsonb_build_array(
       pg_temp.txn('cash_in_present', now() - interval '8 days', 1)))$$, 'upload_window_closed',
   'a phone that ended just over 7 days ago is refused')
) as t (command, error, description);

select is(
  pg_temp.send('a4', '04', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '8 days', 1))),
  'stored',
  'a phone that ended just under 7 days ago can still upload');

-- a1 has a newer pairing with line 1. The line comes from the device row.
select is(
  pg_temp.send('a1', '11', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '132 hours', 2))),
  'stored',
  'a phone that paired again can still upload under its earlier pairing');
select results_eq(
  $$select line_id, line_code from public.transactions where reference like '%.T1000002'$$,
  $$values ('10000000-0000-4000-8000-000000000003'::uuid, '099903'::text)$$,
  'that transaction went to the line of the earlier pairing');

set local request.jwt.claims = '{"role":"anon"}';
set local role anon;
select throws_ok(
  $$select public.upload_batch('20000000-0000-4000-8000-000000000001', '[]')$$,
  '42501', null,
  'signed out: upload_batch is refused');
reset role;
select ok(
  has_function_privilege('authenticated', 'public.upload_batch(uuid, jsonb)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.upload_batch(uuid, jsonb)', 'EXECUTE'),
  'signed-in users can run upload_batch, and the server key cannot');

-- throws_ok does not look at DETAIL and HINT, so these read the whole error.
select is(
  pg_temp.error_of(t.command),
  format('P0001 message=%s detail= hint=', t.error),
  'nothing but the name of the error: ' || t.error)
from (values
  ($$select pg_temp.upload('a1', 'b1', '[]')$$, 'not_allowed'),
  ($$select pg_temp.upload('a5', '05', '[]')$$, 'upload_window_closed'),
  ($$select pg_temp.upload('a1', '01', '{}')$$, 'bad_request'),
  ($$select pg_temp.upload('a1', '01', (select jsonb_agg(5) from generate_series(1, 201)))$$, 'batch_too_large')
) as t (command, error);

-- ---------------------------------------------------------------------------
-- The shape of a batch
-- ---------------------------------------------------------------------------

select is(
  pg_temp.upload('a1', '01', '[]'), '[]'::jsonb,
  'an empty batch gives an empty answer');
select throws_ok(
  $$select pg_temp.upload('a1', '01', pg_temp.txn('cash_in_present', now() - interval '2 days', 3))$$,
  'P0001', 'bad_request',
  'one item that is not in a list is refused');
select throws_ok(
  $$select pg_temp.upload('a1', '01', 'null')$$,
  'P0001', 'bad_request',
  'a JSON null instead of a list is refused');
select throws_ok(
  $$select pg_temp.upload('a1', '01', null)$$,
  'P0001', 'bad_request',
  'no list at all is refused');
select throws_ok(
  $$select pg_temp.upload('b1', 'b1', (
      select jsonb_agg(pg_temp.txn('cash_in_present', now() - interval '2 days', 5000 + n))
      from generate_series(1, 201) n))$$,
  'P0001', 'batch_too_large',
  '201 items are refused');
select is(
  pg_temp.send('b1', 'b1', (
    select jsonb_agg(pg_temp.txn('cash_in_present', now() - interval '2 days', 5000 + n))
    from generate_series(1, 200) n)),
  rtrim(repeat('stored,', 200), ','),
  '200 items are all stored');

-- ---------------------------------------------------------------------------
-- One reference, one row: phone a1 on line 1
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_remote', now() - interval '2 days', 10, jsonb_build_object(
      'sms_time', pg_temp.iso(now() - interval '3 hours'),
      'received_at', pg_temp.iso(now() - interval '2 hours'))))),
  'stored',
  'a new transaction is stored');
select results_eq(
  $$select line_id, device_id, provider, line_code, reference, type, currency,
           amount_cents, net_sent_cents, balance_cents, commission_cents,
           counterparty, counterparty_agent_code, reference_time, sms_time, received_at
    from public.transactions where reference like '%.T1000010'$$,
  $$values ('10000000-0000-4000-8000-000000000001'::uuid, '20000000-0000-4000-8000-000000000001'::uuid,
            'ecocash'::text, '099901'::text, pg_temp.ref('CI', now() - interval '2 days', 10),
            'cash_in_remote'::text, 'USD'::text,
            3000::bigint, 2900::bigint, 82700::bigint, null::bigint,
            'customer'::text, null::text,
            date_trunc('minute', now() - interval '2 days'),
            date_trunc('milliseconds', now() - interval '3 hours'),
            date_trunc('milliseconds', now() - interval '2 hours'))$$,
  'the row holds what the phone sent, and the line and reference time the database worked out');
select ok(
  (select uploaded_at > now() and uploaded_at <= clock_timestamp()
   from public.transactions where reference like '%.T1000010'),
  'the upload time is the real clock, not the start of the transaction');

create temp table row_before as
  select to_jsonb(t) as content from public.transactions t where t.reference like '%.T1000010';

select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_remote', now() - interval '2 days', 10))),
  'duplicate',
  'the same figures again are a duplicate, even with another item id and SMS time');
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_remote', now() - interval '2 days', 10, '{"amount_cents": 3100}'))),
  'conflict',
  'the same reference with another amount is a conflict');
select results_eq(
  $$select c.line_id, c.device_id, c.existing_transaction_id, c.differing_fields
    from public.ledger_conflicts c where c.reference like '%.T1000010'$$,
  $$select t.line_id, t.device_id, t.id, '{amount_cents}'::text[]
    from public.transactions t where t.reference like '%.T1000010'$$,
  'the conflict names the field that differs, and the stored row');
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_remote', now() - interval '2 days', 10, '{"amount_cents": 3100}'))),
  'conflict',
  'the phone gets the same answer when it sends the conflict again');
select is(
  (select count(*) from public.ledger_conflicts where reference like '%.T1000010'),
  1::bigint,
  'the conflict sent again adds no second row');
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 10))),
  'conflict',
  'the same reference with another type is a conflict');
select results_eq(
  $$select differing_fields from public.ledger_conflicts
    where reference like '%.T1000010' and cardinality(differing_fields) > 1$$,
  $$values ('{commission_cents,net_sent_cents,type}'::text[])$$,
  'every differing field is named, in order, missing values included');
select is(
  (select to_jsonb(t) from public.transactions t where t.reference like '%.T1000010'),
  (select content from row_before),
  'after the duplicate and the conflicts, the stored row is unchanged');

select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_out_local', now() - interval '2 days', 11),
    pg_temp.txn('cash_out_local', now() - interval '2 days', 11))),
  'stored,duplicate',
  'one reference twice in one batch is stored once');

-- An agent transfer gives the same reference to both agents.
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('agent_transfer_sent', now() - interval '2 days', 12))),
  'stored',
  'an agent transfer is stored on the sending line');
select is(
  pg_temp.send('b1', 'b1', jsonb_build_array(
    pg_temp.txn('agent_transfer_received', now() - interval '2 days', 12))),
  'stored',
  'the same transfer is also stored on the receiving line');
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('agent_transfer_sent', now() - interval '2 days', 12,
      '{"balance_cents": 82701, "counterparty_agent_code": "099951"}'))),
  'conflict',
  'another balance and agent code are a conflict');
select results_eq(
  $$select differing_fields from public.ledger_conflicts where reference like '%.T1000012'$$,
  $$values ('{balance_cents,counterparty_agent_code}'::text[])$$,
  'the balance and the agent code are both compared');

-- ---------------------------------------------------------------------------
-- A reference held by another line. Owner A archived line 5 and owner B
-- registered its code as line 6. The answer must never depend on A's figures.
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send('a6', '06', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '1 hour', 20))),
  'stored',
  'the archived line''s phone uploads late');
select is(
  pg_temp.send('b2', 'b2', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '1 hour', 20))),
  'conflict',
  'the new line sends the same reference with the SAME figures: conflict, not duplicate');
select is(
  pg_temp.send('b2', 'b2', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '1 hour', 20, '{"amount_cents": 3100}'))),
  'conflict',
  'and with other figures: the same answer');
select results_eq(
  $$select c.differing_fields, c.existing_transaction_id
    from public.ledger_conflicts c where c.line_id = '10000000-0000-4000-8000-000000000006'$$,
  $$select '{line_id}'::text[], t.id from public.transactions t
    where t.line_id = '10000000-0000-4000-8000-000000000005' and t.reference like '%.T1000020'$$,
  'both are one conflict that names only line_id');

select is(
  pg_temp.send('b2', 'b2', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '1 hour', 21))),
  'stored',
  'the new line can also be first');
select is(
  pg_temp.send('a6', '06', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '1 hour', 21))),
  'conflict',
  'then the archived line''s late upload is the conflict');
select results_eq(
  $$select c.differing_fields from public.ledger_conflicts c
    where c.line_id = '10000000-0000-4000-8000-000000000005'$$,
  $$values ('{line_id}'::text[])$$,
  'that conflict names only line_id too');
select is(
  (select count(*) from public.transactions where line_code = '099905'),
  2::bigint,
  'the two lines with one code hold each reference once');

-- A corrected line code. Lines 7 and 8 store one reference under different
-- codes. Then line 8 is archived and line 7 is corrected to line 8's code, so
-- the reference matches two rows: line 7's own and line 8's.
select is(
  pg_temp.send('a7', '07', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 30))),
  'stored',
  'line 7 stores a reference under its first code');
select is(
  pg_temp.send('b3', 'b3', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 30, '{"amount_cents": 5000}'))),
  'stored',
  'line 8 stores the same reference under its own code');

update public.devices set status = 'unpaired', ended_at = now()
  where id = '20000000-0000-4000-8000-0000000000b3';
update public.lines set archived_at = now()
  where id = '10000000-0000-4000-8000-000000000008';
update public.lines set line_code = '099908'
  where id = '10000000-0000-4000-8000-000000000007';

select is(
  pg_temp.send('a7', '07', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 30))),
  'duplicate',
  'after the correction, line 7''s own row is looked at first');
select is(
  pg_temp.send('a7', '07', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 30, '{"amount_cents": 3100}'))),
  'conflict',
  'after the correction, another amount is a conflict');
select results_eq(
  $$select c.differing_fields, c.existing_transaction_id
    from public.ledger_conflicts c where c.line_id = '10000000-0000-4000-8000-000000000007'$$,
  $$select '{amount_cents}'::text[], t.id from public.transactions t
    where t.line_id = '10000000-0000-4000-8000-000000000007'$$,
  'that conflict is with line 7''s own row');
select is(
  pg_temp.send('a7', '07', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 31))),
  'stored',
  'line 7 stores a new transaction after the correction');
select is(
  (select line_code from public.transactions
   where line_id = '10000000-0000-4000-8000-000000000007' and reference like '%.T1000031'),
  '099908',
  'the new row holds the corrected code');

-- ---------------------------------------------------------------------------
-- Time rules. Phone a1 was paired 4 days ago, a2 was replaced 1 day ago, both
-- 30 seconds into a minute.
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send(t.phone, t.device, jsonb_build_array(t.item)), t.expected, t.description)
from (values
  ('a1', '01', pg_temp.txn('cash_in_present', date_trunc('minute', now()) - interval '4 days', 40),
   'stored', 'a reference in the minute of pairing is stored'),
  ('a1', '01', pg_temp.txn('cash_in_present', date_trunc('minute', now()) - interval '4 days 1 minute', 41),
   'rejected:before_pairing', 'a reference in the minute before pairing is rejected'),
  ('a2', '02', pg_temp.txn('cash_in_present', date_trunc('minute', now()) - interval '1 day', 42),
   'stored', 'a reference in the minute the phone ended is stored'),
  ('a2', '02', pg_temp.txn('cash_in_present', date_trunc('minute', now()) - interval '1 day' + interval '1 minute', 43),
   'rejected:after_end', 'a reference in the minute after the phone ended is rejected'),

  -- A reference holds no seconds, so its limits are a minute apart.
  ('a1', '01', pg_temp.txn('cash_in_present', clock_timestamp() + interval '5 minutes', 44),
   'stored', 'a reference up to 5 minutes ahead is stored'),
  ('a1', '01', pg_temp.txn('cash_in_present', clock_timestamp() + interval '7 minutes', 45),
   'rejected:future_time', 'a reference more than 5 minutes ahead is rejected'),
  ('a1', '01', pg_temp.txn('cash_in_present', now() - interval '2 days', 46,
     jsonb_build_object('sms_time', pg_temp.iso(clock_timestamp() + interval '4 minutes 50 seconds'))),
   'stored', 'an SMS time just under 5 minutes ahead is stored'),
  ('a1', '01', pg_temp.txn('cash_in_present', now() - interval '2 days', 47,
     jsonb_build_object('sms_time', pg_temp.iso(clock_timestamp() + interval '5 minutes 20 seconds'))),
   'rejected:future_time', 'an SMS time just over 5 minutes ahead is rejected'),
  ('a1', '01', pg_temp.txn('cash_in_present', now() - interval '2 days', 48,
     jsonb_build_object('received_at', pg_temp.iso(clock_timestamp() + interval '4 minutes 50 seconds'))),
   'stored', 'a received time just under 5 minutes ahead is stored'),
  ('a1', '01', pg_temp.txn('cash_in_present', now() - interval '2 days', 49,
     jsonb_build_object('received_at', pg_temp.iso(clock_timestamp() + interval '5 minutes 20 seconds'))),
   'rejected:future_time', 'a received time just over 5 minutes ahead is rejected'),

  -- An unknown message has no reference, so its SMS time is judged.
  ('a1', '01', pg_temp.unknown(date_trunc('minute', now()) - interval '4 days'),
   'stored', 'an unknown message from the start of the pairing minute is stored'),
  ('a1', '01', pg_temp.unknown(date_trunc('minute', now()) - interval '4 days 1 second'),
   'rejected:before_pairing', 'an unknown message from a second earlier is rejected'),
  ('a2', '02', pg_temp.unknown(date_trunc('minute', now()) - interval '1 day' + interval '59 seconds'),
   'stored', 'an unknown message from the last second of the end minute is stored'),
  ('a2', '02', pg_temp.unknown(date_trunc('minute', now()) - interval '1 day' + interval '60 seconds'),
   'rejected:after_end', 'an unknown message from a second later is rejected'),
  ('a1', '01', pg_temp.unknown(clock_timestamp() + interval '5 minutes 20 seconds'),
   'rejected:future_time', 'an unknown message more than 5 minutes ahead is rejected'),
  ('a1', '01', pg_temp.unknown(now() - interval '2 days',
     jsonb_build_object('received_at', pg_temp.iso(clock_timestamp() + interval '5 minutes 20 seconds'))),
   'rejected:future_time', 'an unknown message received more than 5 minutes ahead is rejected')
) as t (phone, device, item, expected, description);

-- 00:30 in Zimbabwe, two days ago, is 22:30 UTC the day before that.
select is(
  pg_temp.send('a1', '01', jsonb_build_array(pg_temp.txn('cash_in_present',
    ((now() at time zone 'Africa/Harare')::date - 2 + time '00:30') at time zone 'Africa/Harare', 50))),
  'stored',
  'a reference at 00:30 is stored');
select is(
  (select reference_time at time zone 'UTC' from public.transactions where reference like '%.0030.T1000050'),
  (now() at time zone 'Africa/Harare')::date - 3 + time '22:30',
  'a reference at 00:30 in Zimbabwe is 22:30 UTC the day before');

-- ---------------------------------------------------------------------------
-- Bad items. Each differs from a good item in the one way described.
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn(t.type, now() - interval '2 days', 60, t.changes::jsonb) - t.removed)),
  'rejected:bad_format',
  'bad format: ' || t.description)
from (values
  -- Keys
  ('cash_in_present', '{"note": "x"}', '', 'an unknown key'),
  ('cash_in_present', '{"reference_time": "2026-12-01T10:00:00Z"}', '', 'a reference_time key'),
  ('cash_in_present', '{"provider": "ecocash"}', '', 'a provider key'),
  ('cash_in_present', '{}', 'balance_cents', 'a missing balance_cents key'),
  ('cash_in_present', '{}', 'net_sent_cents', 'a missing key whose value would be null'),
  ('cash_in_present', '{}', 'client_item_id', 'a missing client_item_id key'),
  ('cash_in_present', '{}', 'kind', 'a missing kind key'),
  ('cash_in_present', '{"kind": "other"}', '', 'an unknown kind'),

  -- JSON types and forms
  ('cash_in_present', '{"amount_cents": 100.5}', '', 'half a cent'),
  ('cash_in_present', '{"amount_cents": "3000"}', '', 'an amount sent as text'),
  ('cash_in_present', '{"amount_cents": 1000000000000000000000}', '', 'an amount too large for the column'),
  ('cash_in_present', '{"sms_time": "2026-12-01T10:00:00"}', '', 'a time without Z'),
  ('cash_in_present', '{"sms_time": "2026-12-01T10:00:00+02:00"}', '', 'a time with an offset instead of Z'),
  ('cash_in_present', '{"sms_time": "now"}', '', 'a word instead of a time'),
  ('cash_in_present', '{"sms_time": "2026-13-01T10:00:00Z"}', '', 'a time in month 13'),
  ('cash_in_present', '{"received_at": null}', '', 'no received time'),
  ('cash_in_present', '{"reference": 5}', '', 'a reference sent as a number'),
  ('cash_in_present', '{"reference": null}', '', 'no reference'),
  ('cash_in_present', '{"reference": "not a reference"}', '', 'a reference in another form'),
  ('cash_in_present', '{"client_item_id": "not-a-uuid"}', '', 'an item id that is not a uuid'),
  ('cash_in_present', '{"client_item_id": null}', '', 'no item id'),
  ('agent_transfer_sent', '{"counterparty_agent_code": 99950}', '', 'an agent code sent as a number'),

  -- Values the table refuses
  ('cash_in_present', '{"type": "unknown", "commission_cents": null}', '', 'an unknown type'),
  ('cash_in_present', '{"currency": "ZWG"}', '', 'a currency other than USD'),
  ('cash_in_present', '{"type": "cash_out_local", "commission_cents": null}', '', 'a cash-out with a CI reference'),
  ('cash_in_remote', '{"net_sent_cents": 3001}', '', 'net sent above the amount'),
  ('cash_out_local', '{"balance_cents": null}', '', 'a cash-out without a balance'),
  ('commission_payout', '{"balance_cents": 82700}', '', 'a balance on a commission payout'),
  ('cash_out_local', '{"commission_cents": 12}', '', 'commission on a cash-out'),
  ('cash_in_present', '{"counterparty_agent_code": "099950"}', '', 'an agent code on a cash-in'),
  ('agent_transfer_sent', '{"counterparty_agent_code": "0999"}', '', 'a 4-digit agent code'),
  ('agent_transfer_sent', '{"counterparty_agent_code": "099900000"}', '', 'a 9-digit agent code'),
  ('cash_in_present', '{"counterparty": "agent"}', '', 'a cash-in with an agent'),
  ('cash_in_present', '{"reference": "CI261332.1849.T1000060"}', '', 'a reference with a date that does not exist'),
  -- Two days ago, so that only the hour is wrong and not the pairing time.
  ('cash_in_present', jsonb_build_object('reference',
     'CI' || to_char((now() - interval '2 days') at time zone 'Africa/Harare', 'YYMMDD') || '.2400.T1000060')::text,
   '', 'a reference at 24:00')
) as t (type, changes, removed, description);

select is(
  (select count(*) from public.transactions where reference like '%.T1000060'),
  0::bigint,
  'none of the bad items was stored');
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 60))),
  'stored',
  'the good item they were all made from is stored');

select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.unknown(now() - interval '2 days', t.changes::jsonb) - t.removed)),
  'rejected:bad_format',
  'bad format, unknown message: ' || t.description)
from (values
  ('{}', 'balance_cents', 'a missing balance_cents key'),
  ('{"amount_cents": 3000}', '', 'a key that belongs to transactions'),
  ('{"balance_cents": -1}', '', 'a balance below 0'),
  ('{"balance_cents": 100.5}', '', 'half a cent')
) as t (changes, removed, description);

-- The phone tries again later after future_time, so that answer must never
-- hide a fault that time will not cure.
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 61, jsonb_build_object(
      'amount_cents', 0,
      'received_at', pg_temp.iso(clock_timestamp() + interval '1 hour'))))),
  'rejected:bad_format',
  'an amount of 0 from the future is bad_format, not future_time');

-- ---------------------------------------------------------------------------
-- A bad item never stops the others
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send('a1', '01', '[5, "text", null, [], {}]'),
  'rejected:bad_format,rejected:bad_format,rejected:bad_format,rejected:bad_format,rejected:bad_format',
  'items that are not objects, and an empty object, are each rejected');
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 70),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 71, '{"amount_cents": 0}'),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 72))),
  'stored,rejected:bad_format,stored',
  'one bad transaction in three leaves the other two stored');

-- The fingerprint locks are taken before the items are judged one by one, so
-- a skeleton that is not a good text must not break the batch there.
select is(
  pg_temp.send('a1', '01', jsonb_build_array(
    5,
    pg_temp.unknown(now() - interval '2 days', '{"skeleton": 12345}'),
    pg_temp.unknown(now() - interval '2 days', '{"skeleton": null}'),
    pg_temp.unknown(now() - interval '2 days') - 'skeleton',
    pg_temp.unknown(now() - interval '2 days', jsonb_build_object('skeleton', repeat('W ', 500000))),
    pg_temp.unknown(now() - interval '2 days'))),
  'rejected:bad_format,rejected:bad_format,rejected:bad_format,rejected:bad_format,rejected:bad_format,stored',
  'unknown messages with a bad skeleton leave the good one stored');

-- ---------------------------------------------------------------------------
-- The whole answer: one result per item, in input order, counted from 0. The
-- item id is null when the item has no valid one. "reason" is there only for
-- a rejected item.
-- ---------------------------------------------------------------------------

select is(
  pg_temp.upload('a1', '01', jsonb_build_array(
    pg_temp.txn('cash_in_present', now() - interval '2 days', 80,
      '{"client_item_id": "50000000-0000-4000-8000-000000000001"}'),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 80,
      '{"client_item_id": "50000000-0000-4000-8000-000000000002"}'),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 80,
      '{"client_item_id": "50000000-0000-4000-8000-000000000003", "amount_cents": 3100}'),
    pg_temp.txn('cash_in_present', now() - interval '5 days', 81,
      '{"client_item_id": "50000000-0000-4000-8000-000000000004"}'),
    5,
    pg_temp.unknown(now() - interval '2 days',
      '{"client_item_id": "50000000-0000-4000-8000-000000000005"}'),
    pg_temp.unknown(now() - interval '2 days',
      '{"client_item_id": "50000000-0000-4000-8000-000000000005"}'),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 82,
      '{"client_item_id": "not-a-uuid"}'),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 83,
      '{"client_item_id": "50000000-0000-4000-8000-000000000006", "note": "x"}'),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 84,
      '{"client_item_id": "50000000-0000-4000-8000-000000000007"}'))),
  '[
    {"index": 0, "client_item_id": "50000000-0000-4000-8000-000000000001", "result": "stored"},
    {"index": 1, "client_item_id": "50000000-0000-4000-8000-000000000002", "result": "duplicate"},
    {"index": 2, "client_item_id": "50000000-0000-4000-8000-000000000003", "result": "conflict"},
    {"index": 3, "client_item_id": "50000000-0000-4000-8000-000000000004", "result": "rejected", "reason": "before_pairing"},
    {"index": 4, "client_item_id": null, "result": "rejected", "reason": "bad_format"},
    {"index": 5, "client_item_id": "50000000-0000-4000-8000-000000000005", "result": "stored"},
    {"index": 6, "client_item_id": "50000000-0000-4000-8000-000000000005", "result": "duplicate"},
    {"index": 7, "client_item_id": null, "result": "rejected", "reason": "bad_format"},
    {"index": 8, "client_item_id": "50000000-0000-4000-8000-000000000006", "result": "rejected", "reason": "bad_format"},
    {"index": 9, "client_item_id": "50000000-0000-4000-8000-000000000007", "result": "stored"}
  ]'::jsonb,
  'a mixed batch gives one exact result per item');

-- ---------------------------------------------------------------------------
-- An error nobody expected: the whole batch fails, says nothing about the
-- row, and can be sent again. A trigger that exists only in this test makes
-- one. Both objects vanish with the rollback.
-- ---------------------------------------------------------------------------

create function public.test_unexpected_error() returns trigger
language plpgsql as $$
begin
  raise exception 'invented fault' using
    errcode = '40P01', detail = 'invented detail', hint = 'invented hint';
end;
$$;
create trigger test_unexpected_error before insert on public.transactions
  for each row execute function public.test_unexpected_error();

create temp table failing_batch as
  select jsonb_build_array(
    pg_temp.unknown(now() - interval '2 days',
      '{"client_item_id": "50000000-0000-4000-8000-000000000008"}'),
    pg_temp.txn('cash_in_present', now() - interval '2 days', 90)) as items;

select is(
  pg_temp.error_of($$select pg_temp.upload('a1', '01', (select items from failing_batch))$$),
  'P0001 message=upload_failed detail= hint=',
  'an unexpected error fails the whole batch and gives no details');
select is(
  (select count(*) from public.unknown_messages
   where client_item_id = '50000000-0000-4000-8000-000000000008'),
  0::bigint,
  'nothing of the failed batch is kept, not even the item before the error');

-- P0001 is the code of the named errors, but also Postgres's default for any
-- plain "raise exception". One with a figure in its text must not get through.
create or replace function public.test_unexpected_error() returns trigger
language plpgsql as $$
begin
  raise exception 'invented figure %', new.amount_cents;
end;
$$;
select is(
  pg_temp.error_of($$select pg_temp.upload('a1', '01', (select items from failing_batch))$$),
  'P0001 message=upload_failed detail= hint=',
  'an unexpected error under P0001 gives no details either');

drop trigger test_unexpected_error on public.transactions;
select is(
  pg_temp.send('a1', '01', (select items from failing_batch)),
  'stored,stored',
  'the same batch sent again is stored');

-- ---------------------------------------------------------------------------
-- After everything above: no gaps, and every chain is whole
-- ---------------------------------------------------------------------------

select is_empty(
  $$select line_id from public.transactions
    group by line_id having min(seq) <> 1 or max(seq) <> count(*)$$,
  'on every line the numbers run from 1 with no gaps');
select is_empty(
  'select id from public.lines where internal.verify_ledger_chain(id) is not null',
  'every line''s chain is whole');

select * from finish();

rollback;
