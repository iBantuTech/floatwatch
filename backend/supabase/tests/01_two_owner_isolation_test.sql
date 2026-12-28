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

select plan(52);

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

select * from finish();

rollback;
