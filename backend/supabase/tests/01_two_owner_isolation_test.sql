-- Two-owner isolation: neither owner can see or change anything of the other's.
--
-- Everything runs in one transaction that is rolled back, so nothing is kept.
-- All data is invented. Line codes come from the reserved range 099900-099999.
--
-- How the test changes user:
--   request.jwt.claims       what the sign-in token would say (auth.uid() reads it)
--   set local role ...       the database role the API uses for signed-in users
--   reset role               back to postgres, which sees every row
--
-- A blocked UPDATE can report 0 rows instead of an error, so after each
-- owner's attempts the rows are compared, as postgres, with a copy taken first.

begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(81);

-- ---------------------------------------------------------------------------
-- Invented data: two owners, each with one line, one phone and one open code
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  ('00000000-0000-4000-8000-00000000000a', 'authenticated', 'authenticated', 'owner-a@example.test', false),
  ('00000000-0000-4000-8000-00000000000b', 'authenticated', 'authenticated', 'owner-b@example.test', false),
  ('00000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000b1', 'authenticated', 'authenticated', null, true);

insert into public.owners (id, display_name) values
  ('00000000-0000-4000-8000-00000000000a', 'Owner A'),
  ('00000000-0000-4000-8000-00000000000b', 'Owner B');

insert into public.lines (id, owner_id, provider, line_code, worker_name) values
  ('10000000-0000-4000-8000-00000000000a', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099901', 'Worker A'),
  ('10000000-0000-4000-8000-00000000000b', '00000000-0000-4000-8000-00000000000b', 'ecocash', '099902', 'Worker B');

insert into public.devices (id, line_id, auth_user_id, status, paired_at) values
  ('20000000-0000-4000-8000-00000000000a', '10000000-0000-4000-8000-00000000000a', '00000000-0000-4000-8000-0000000000a1', 'active', now()),
  ('20000000-0000-4000-8000-00000000000b', '10000000-0000-4000-8000-00000000000b', '00000000-0000-4000-8000-0000000000b1', 'active', now());

insert into public.pairing_codes (id, line_id, code_hash, created_by, expires_at) values
  ('30000000-0000-4000-8000-00000000000a', '10000000-0000-4000-8000-00000000000a', encode(sha256('invented code a'::bytea), 'hex'), '00000000-0000-4000-8000-00000000000a', now() + interval '10 minutes'),
  ('30000000-0000-4000-8000-00000000000b', '10000000-0000-4000-8000-00000000000b', encode(sha256('invented code b'::bytea), 'hex'), '00000000-0000-4000-8000-00000000000b', now() + interval '10 minutes');

-- Every row of the four tables as one value. Called as postgres only.
create function pg_temp.all_rows() returns jsonb
language sql as $$
  select jsonb_build_object(
    'owners',        (select jsonb_agg(to_jsonb(o) order by o.id) from public.owners o),
    'lines',         (select jsonb_agg(to_jsonb(l) order by l.id) from public.lines l),
    'devices',       (select jsonb_agg(to_jsonb(d) order by d.id) from public.devices d),
    'pairing_codes', (select jsonb_agg(to_jsonb(p) order by p.id) from public.pairing_codes p)
  );
$$;

create temp table rows_before as select pg_temp.all_rows() as content;

-- ---------------------------------------------------------------------------
-- Owner A, trying to reach owner B
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;

-- Reading. Exactly their own row: proves they see theirs and not the other's.
select results_eq(
  'select id from public.owners',
  array['00000000-0000-4000-8000-00000000000a'::uuid],
  'A reads only their own owners row');
select results_eq(
  'select id from public.lines',
  array['10000000-0000-4000-8000-00000000000a'::uuid],
  'A reads only their own line');
select results_eq(
  'select id from public.devices',
  array['20000000-0000-4000-8000-00000000000a'::uuid],
  'A reads only the phone of their own line');
select throws_ok(
  'select id from public.pairing_codes',
  '42501', null,
  'A cannot read pairing codes at all');

-- Adding
select throws_ok(
  $$insert into public.owners (id, display_name)
    values ('00000000-0000-4000-8000-00000000000b', 'Changed')$$,
  '42501', null,
  'A cannot add an owners row for B');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000b', 'ecocash', '099903')$$,
  '42501', null,
  'A cannot add a line for B');
select throws_ok(
  $$insert into public.devices (line_id, auth_user_id, status, paired_at)
    values ('10000000-0000-4000-8000-00000000000b', '00000000-0000-4000-8000-00000000000a', 'active', now())$$,
  '42501', null,
  'A cannot add a phone to B''s line');
select throws_ok(
  $$insert into public.pairing_codes (line_id, code_hash, created_by, expires_at)
    values ('10000000-0000-4000-8000-00000000000b', repeat('0', 64), '00000000-0000-4000-8000-00000000000a', now() + interval '10 minutes')$$,
  '42501', null,
  'A cannot add a pairing code to B''s line');

-- Changing. The first two updates name B's row. Reading a column in WHERE makes
-- Postgres apply the read policy too, which hides B's row by itself, so they do
-- not test the update policy. The two updates without a filter do: they write
-- the value A already has, so "every row is unchanged" below fails if they
-- reach a row of B's.
select lives_ok(
  $$update public.owners set display_name = 'Changed'
    where id = '00000000-0000-4000-8000-00000000000b'$$,
  'A''s update of B''s owners row finds no row');
select lives_ok(
  $$update public.lines set worker_name = 'Changed'
    where id = '10000000-0000-4000-8000-00000000000b'$$,
  'A''s update of B''s line finds no row');
select throws_ok(
  $$update public.lines set owner_id = '00000000-0000-4000-8000-00000000000a'
    where id = '10000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'A cannot take over B''s line');
select throws_ok(
  $$update public.devices set status = 'unpaired', ended_at = now()
    where id = '20000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'A cannot update B''s phone');
select throws_ok(
  $$update public.pairing_codes set expires_at = now()
    where id = '30000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'A cannot update B''s pairing code');
select lives_ok(
  $$update public.owners set display_name = 'Owner A'$$,
  'A''s update without a filter reaches only their own row');
select lives_ok(
  $$update public.lines set worker_name = 'Worker A'$$,
  'A''s update without a filter reaches only their own line');

-- Deleting
select throws_ok(
  $$delete from public.owners where id = '00000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'A cannot delete B''s owners row');
select throws_ok(
  $$delete from public.lines where id = '10000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'A cannot delete B''s line');
select throws_ok(
  $$delete from public.devices where id = '20000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'A cannot delete B''s phone');
select throws_ok(
  $$delete from public.pairing_codes where id = '30000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'A cannot delete B''s pairing code');

-- Functions. "Not yours" and "does not exist" must give the same error, so
-- the answer never reveals that B's line or phone exists.
select throws_ok(
  $$select public.create_pairing_code('10000000-0000-4000-8000-00000000000b')$$,
  'P0001', 'line_not_found',
  'A cannot create a pairing code for B''s line');
select throws_ok(
  $$select public.create_pairing_code('99999999-9999-4999-8999-999999999999')$$,
  'P0001', 'line_not_found',
  'A gets the same error for a code on a line that does not exist');
select throws_ok(
  $$select public.archive_line('10000000-0000-4000-8000-00000000000b')$$,
  'P0001', 'line_not_found',
  'A cannot archive B''s line');
select throws_ok(
  $$select public.archive_line('99999999-9999-4999-8999-999999999999')$$,
  'P0001', 'line_not_found',
  'A gets the same error for archiving a line that does not exist');
select throws_ok(
  $$select public.unpair_device('20000000-0000-4000-8000-00000000000b')$$,
  'P0001', 'device_not_found',
  'A cannot unpair B''s phone');
select throws_ok(
  $$select public.unpair_device('99999999-9999-4999-8999-999999999999')$$,
  'P0001', 'device_not_found',
  'A gets the same error for unpairing a phone that does not exist');

reset role;
select is(
  pg_temp.all_rows(),
  (select content from rows_before),
  'after A''s attempts, every row is unchanged');

-- ---------------------------------------------------------------------------
-- Owner B, trying to reach owner A (the same checks the other way)
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000b","role":"authenticated","is_anonymous":false}';
set local role authenticated;

-- Reading
select results_eq(
  'select id from public.owners',
  array['00000000-0000-4000-8000-00000000000b'::uuid],
  'B reads only their own owners row');
select results_eq(
  'select id from public.lines',
  array['10000000-0000-4000-8000-00000000000b'::uuid],
  'B reads only their own line');
select results_eq(
  'select id from public.devices',
  array['20000000-0000-4000-8000-00000000000b'::uuid],
  'B reads only the phone of their own line');
select throws_ok(
  'select id from public.pairing_codes',
  '42501', null,
  'B cannot read pairing codes at all');

-- Adding
select throws_ok(
  $$insert into public.owners (id, display_name)
    values ('00000000-0000-4000-8000-00000000000a', 'Changed')$$,
  '42501', null,
  'B cannot add an owners row for A');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099903')$$,
  '42501', null,
  'B cannot add a line for A');
select throws_ok(
  $$insert into public.devices (line_id, auth_user_id, status, paired_at)
    values ('10000000-0000-4000-8000-00000000000a', '00000000-0000-4000-8000-00000000000b', 'active', now())$$,
  '42501', null,
  'B cannot add a phone to A''s line');
select throws_ok(
  $$insert into public.pairing_codes (line_id, code_hash, created_by, expires_at)
    values ('10000000-0000-4000-8000-00000000000a', repeat('0', 64), '00000000-0000-4000-8000-00000000000b', now() + interval '10 minutes')$$,
  '42501', null,
  'B cannot add a pairing code to A''s line');

-- Changing
select lives_ok(
  $$update public.owners set display_name = 'Changed'
    where id = '00000000-0000-4000-8000-00000000000a'$$,
  'B''s update of A''s owners row finds no row');
select lives_ok(
  $$update public.lines set worker_name = 'Changed'
    where id = '10000000-0000-4000-8000-00000000000a'$$,
  'B''s update of A''s line finds no row');
select throws_ok(
  $$update public.lines set owner_id = '00000000-0000-4000-8000-00000000000b'
    where id = '10000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'B cannot take over A''s line');
select throws_ok(
  $$update public.devices set status = 'unpaired', ended_at = now()
    where id = '20000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'B cannot update A''s phone');
select throws_ok(
  $$update public.pairing_codes set expires_at = now()
    where id = '30000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'B cannot update A''s pairing code');
select lives_ok(
  $$update public.owners set display_name = 'Owner B'$$,
  'B''s update without a filter reaches only their own row');
select lives_ok(
  $$update public.lines set worker_name = 'Worker B'$$,
  'B''s update without a filter reaches only their own line');

-- Deleting
select throws_ok(
  $$delete from public.owners where id = '00000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'B cannot delete A''s owners row');
select throws_ok(
  $$delete from public.lines where id = '10000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'B cannot delete A''s line');
select throws_ok(
  $$delete from public.devices where id = '20000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'B cannot delete A''s phone');
select throws_ok(
  $$delete from public.pairing_codes where id = '30000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'B cannot delete A''s pairing code');

-- Functions
select throws_ok(
  $$select public.create_pairing_code('10000000-0000-4000-8000-00000000000a')$$,
  'P0001', 'line_not_found',
  'B cannot create a pairing code for A''s line');
select throws_ok(
  $$select public.create_pairing_code('99999999-9999-4999-8999-999999999999')$$,
  'P0001', 'line_not_found',
  'B gets the same error for a code on a line that does not exist');
select throws_ok(
  $$select public.archive_line('10000000-0000-4000-8000-00000000000a')$$,
  'P0001', 'line_not_found',
  'B cannot archive A''s line');
select throws_ok(
  $$select public.archive_line('99999999-9999-4999-8999-999999999999')$$,
  'P0001', 'line_not_found',
  'B gets the same error for archiving a line that does not exist');
select throws_ok(
  $$select public.unpair_device('20000000-0000-4000-8000-00000000000a')$$,
  'P0001', 'device_not_found',
  'B cannot unpair A''s phone');
select throws_ok(
  $$select public.unpair_device('99999999-9999-4999-8999-999999999999')$$,
  'P0001', 'device_not_found',
  'B gets the same error for unpairing a phone that does not exist');

reset role;
select is(
  pg_temp.all_rows(),
  (select content from rows_before),
  'after B''s attempts, every row is unchanged');

-- ---------------------------------------------------------------------------
-- The ledger tables (Task 6). Each owner also gets an archived line, whose
-- rows they must keep seeing. Every line has one transaction, one unknown
-- message and one conflict, added directly as postgres. Ids ending in a and a2
-- are A's, those ending in b and b2 are B's; a2 and b2 are the archived lines.
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  ('00000000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000b2', 'authenticated', 'authenticated', null, true);

insert into public.lines (id, owner_id, provider, line_code, archived_at) values
  ('10000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099911', now()),
  ('10000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-00000000000b', 'ecocash', '099912', now());

insert into public.devices (id, line_id, auth_user_id, status, paired_at, ended_at) values
  ('20000000-0000-4000-8000-0000000000a2', '10000000-0000-4000-8000-0000000000a2', '00000000-0000-4000-8000-0000000000a2', 'unpaired', now() - interval '1 day', now()),
  ('20000000-0000-4000-8000-0000000000b2', '10000000-0000-4000-8000-0000000000b2', '00000000-0000-4000-8000-0000000000b2', 'unpaired', now() - interval '1 day', now());

insert into public.transactions
  (id, line_id, device_id, provider, line_code, reference, type, currency, amount_cents,
   balance_cents, commission_cents, counterparty, reference_time, sms_time, received_at, uploaded_at)
select ('40000000-0000-4000-8000-' || r.id)::uuid, ('10000000-0000-4000-8000-' || r.id)::uuid,
       ('20000000-0000-4000-8000-' || r.id)::uuid, 'ecocash', r.line_code, r.reference,
       'cash_in_present', 'USD', 3000, 82700, 12, 'customer', '2026-11-18T16:49:00Z', now(), now(), now()
from (values
  ('00000000000a', '099901', 'CI261118.1849.T1000001'),
  ('0000000000a2', '099911', 'CI261118.1849.T1000002'),
  ('00000000000b', '099902', 'CI261118.1849.T1000003'),
  ('0000000000b2', '099912', 'CI261118.1849.T1000004')
) as r (id, line_code, reference);

insert into public.unknown_messages
  (id, line_id, device_id, client_item_id, skeleton, sms_time, received_at, uploaded_at)
select ('50000000-0000-4000-8000-' || r.id)::uuid, ('10000000-0000-4000-8000-' || r.id)::uuid,
       ('20000000-0000-4000-8000-' || r.id)::uuid, gen_random_uuid(), 'W USD 99.99', now(), now(), now()
from (values ('00000000000a'), ('0000000000a2'), ('00000000000b'), ('0000000000b2')) as r (id);

-- The conflict on each archived line points at the other owner's transaction,
-- which is why no owner may read existing_transaction_id.
insert into public.ledger_conflicts
  (id, line_id, device_id, reference, existing_transaction_id, differing_fields, detected_at)
select ('60000000-0000-4000-8000-' || r.id)::uuid, ('10000000-0000-4000-8000-' || r.id)::uuid,
       ('20000000-0000-4000-8000-' || r.id)::uuid, 'CI261118.1849.T1000009',
       ('40000000-0000-4000-8000-' || r.existing)::uuid, r.fields::text[], now()
from (values
  ('00000000000a', '00000000000a', '{amount_cents}'),
  ('0000000000a2', '00000000000b', '{line_id}'),
  ('00000000000b', '00000000000b', '{amount_cents}'),
  ('0000000000b2', '00000000000a', '{line_id}')
) as r (id, existing, fields);

-- Every row of the four ledger tables as one value. Called as postgres only.
create function pg_temp.all_ledger_rows() returns jsonb
language sql as $$
  select jsonb_build_object(
    'transactions',     (select jsonb_agg(to_jsonb(t) order by t.id) from public.transactions t),
    'unknown_messages', (select jsonb_agg(to_jsonb(u) order by u.id) from public.unknown_messages u),
    'ledger_conflicts', (select jsonb_agg(to_jsonb(c) order by c.id) from public.ledger_conflicts c),
    'support_alerts',   (select jsonb_agg(to_jsonb(s) order by s.id) from public.support_alerts s)
  );
$$;

create temp table ledger_before as select pg_temp.all_ledger_rows() as content;

-- Owner A. Each read must give exactly A's two rows: both are there, and none
-- of B's.
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;

select results_eq(
  'select id from public.transactions order by id',
  array['40000000-0000-4000-8000-00000000000a'::uuid, '40000000-0000-4000-8000-0000000000a2'::uuid],
  'A reads the transactions of their live and archived lines, and no others');
select results_eq(
  'select id from public.unknown_messages order by id',
  array['50000000-0000-4000-8000-00000000000a'::uuid, '50000000-0000-4000-8000-0000000000a2'::uuid],
  'A reads the unknown messages of their live and archived lines, and no others');
select results_eq(
  'select id from public.ledger_conflicts order by id',
  array['60000000-0000-4000-8000-00000000000a'::uuid, '60000000-0000-4000-8000-0000000000a2'::uuid],
  'A reads the conflicts of their live and archived lines, and no others');
select throws_ok(
  'select existing_transaction_id from public.ledger_conflicts',
  '42501', null,
  'A cannot read which transaction a conflict points at');
select throws_ok(
  'select * from public.ledger_conflicts',
  '42501', null,
  'A must name the columns of a conflict: select * is refused');
select throws_ok(
  'select id from public.support_alerts',
  '42501', null,
  'A cannot read support alerts');
select throws_ok(
  $$insert into public.transactions (line_id) values ('10000000-0000-4000-8000-00000000000a')$$,
  '42501', null,
  'A cannot add a transaction, not even to their own line');
select throws_ok(
  $$insert into public.unknown_messages (line_id) values ('10000000-0000-4000-8000-00000000000a')$$,
  '42501', null,
  'A cannot add an unknown message');
select throws_ok(
  $$insert into public.ledger_conflicts (line_id) values ('10000000-0000-4000-8000-00000000000a')$$,
  '42501', null,
  'A cannot add a conflict');

-- Owner B, the same the other way
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000b","role":"authenticated","is_anonymous":false}';
set local role authenticated;

select results_eq(
  'select id from public.transactions order by id',
  array['40000000-0000-4000-8000-00000000000b'::uuid, '40000000-0000-4000-8000-0000000000b2'::uuid],
  'B reads the transactions of their live and archived lines, and no others');
select results_eq(
  'select id from public.unknown_messages order by id',
  array['50000000-0000-4000-8000-00000000000b'::uuid, '50000000-0000-4000-8000-0000000000b2'::uuid],
  'B reads the unknown messages of their live and archived lines, and no others');
select results_eq(
  'select id from public.ledger_conflicts order by id',
  array['60000000-0000-4000-8000-00000000000b'::uuid, '60000000-0000-4000-8000-0000000000b2'::uuid],
  'B reads the conflicts of their live and archived lines, and no others');
select throws_ok(
  'select existing_transaction_id from public.ledger_conflicts',
  '42501', null,
  'B cannot read which transaction a conflict points at');
select throws_ok(
  'select * from public.ledger_conflicts',
  '42501', null,
  'B must name the columns of a conflict: select * is refused');
select throws_ok(
  'select id from public.support_alerts',
  '42501', null,
  'B cannot read support alerts');
select throws_ok(
  $$insert into public.transactions (line_id) values ('10000000-0000-4000-8000-00000000000b')$$,
  '42501', null,
  'B cannot add a transaction, not even to their own line');
select throws_ok(
  $$insert into public.unknown_messages (line_id) values ('10000000-0000-4000-8000-00000000000b')$$,
  '42501', null,
  'B cannot add an unknown message');
select throws_ok(
  $$insert into public.ledger_conflicts (line_id) values ('10000000-0000-4000-8000-00000000000b')$$,
  '42501', null,
  'B cannot add a conflict');

-- A's phone: it reads nothing, not even what it sent, and cannot upload as
-- B's phone.
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","is_anonymous":true}';
set local role authenticated;

select is_empty('select id from public.transactions', 'A''s phone reads no transaction');
select is_empty('select id from public.unknown_messages', 'A''s phone reads no unknown message');
select is_empty('select id from public.ledger_conflicts', 'A''s phone reads no conflict');
select throws_ok('select id from public.support_alerts', '42501', null, 'A''s phone cannot read support alerts');
select throws_ok(
  $$select public.upload_batch('20000000-0000-4000-8000-00000000000b', '[]')$$,
  'P0001', 'not_allowed',
  'A''s phone cannot upload with the device id of B''s phone');

-- B's phone, the same the other way
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated","is_anonymous":true}';
set local role authenticated;

select is_empty('select id from public.transactions', 'B''s phone reads no transaction');
select is_empty('select id from public.unknown_messages', 'B''s phone reads no unknown message');
select is_empty('select id from public.ledger_conflicts', 'B''s phone reads no conflict');
select throws_ok('select id from public.support_alerts', '42501', null, 'B''s phone cannot read support alerts');
select throws_ok(
  $$select public.upload_batch('20000000-0000-4000-8000-00000000000a', '[]')$$,
  'P0001', 'not_allowed',
  'B''s phone cannot upload with the device id of A''s phone');

reset role;
select is(
  pg_temp.all_ledger_rows(),
  (select content from ledger_before),
  'after everyone''s attempts, every ledger row is unchanged');

select * from finish();

rollback;
