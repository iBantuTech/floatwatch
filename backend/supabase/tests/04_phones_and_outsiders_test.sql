-- Phones and outsiders: what a phone can see while it is paired and after it
-- has ended, that everyone else sees nothing, and who holds which rights.
--
-- Everything runs in one transaction that is rolled back, so nothing is kept.
-- All data is invented. Line codes come from the reserved range 099900-099999.
--
-- A read can be stopped in two ways, and both are tested:
--   error 42501  the role has no right to the table at all
--   no rows      the role may read the table, but no policy shows it a row

begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(57);

-- ---------------------------------------------------------------------------
-- Invented data
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  ('00000000-0000-4000-8000-00000000000a', 'authenticated', 'authenticated', 'owner-a@example.test', false),
  ('00000000-0000-4000-8000-00000000000b', 'authenticated', 'authenticated', 'owner-b@example.test', false),
  -- a1 active on line 1 (and ended on line 3), a2 replaced by a3 on line 2,
  -- a4 unpaired from line 3, a5 active on line 4, b1 active on B's line
  ('00000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a3', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a4', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a5', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000b1', 'authenticated', 'authenticated', null, true),
  -- anonymous, never paired
  ('00000000-0000-4000-8000-0000000000c1', 'authenticated', 'authenticated', null, true),
  -- anonymous, never paired, whose token will leave out is_anonymous
  ('00000000-0000-4000-8000-0000000000c2', 'authenticated', 'authenticated', null, true);

insert into public.owners (id, display_name) values
  ('00000000-0000-4000-8000-00000000000a', 'Owner A'),
  ('00000000-0000-4000-8000-00000000000b', 'Owner B');

insert into public.lines (id, owner_id, provider, line_code, worker_name, open_time, close_time, open_days) values
  ('10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099901', 'Worker One', '08:00', '17:30', '{1,2,3}'),
  ('10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099902', 'Worker Two', '07:00', '19:00', '{1}'),
  ('10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099903', 'Worker Three', '07:00', '19:00', '{1}'),
  ('10000000-0000-4000-8000-000000000004', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099904', 'Worker Four', '07:00', '19:00', '{1}'),
  ('10000000-0000-4000-8000-00000000000b', '00000000-0000-4000-8000-00000000000b', 'ecocash', '099905', 'Worker B', '07:00', '19:00', '{1}');

insert into public.devices (id, line_id, auth_user_id, status, paired_at, ended_at) values
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'active', now(), null),
  ('20000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a2', 'replaced', now() - interval '1 day', now()),
  ('20000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a3', 'active', now(), null),
  ('20000000-0000-4000-8000-000000000004', '10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000000a4', 'unpaired', now() - interval '1 day', now()),
  ('20000000-0000-4000-8000-000000000005', '10000000-0000-4000-8000-000000000004', '00000000-0000-4000-8000-0000000000a5', 'active', now(), null),
  ('20000000-0000-4000-8000-000000000006', '10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000000a1', 'replaced', now() - interval '2 days', now() - interval '1 day'),
  ('20000000-0000-4000-8000-00000000000b', '10000000-0000-4000-8000-00000000000b', '00000000-0000-4000-8000-0000000000b1', 'active', now(), null);

-- A good code: open, unexpired, on a live line.
insert into public.pairing_codes (line_id, code_hash, created_by, expires_at) values
  ('10000000-0000-4000-8000-000000000001', encode(sha256(convert_to(repeat('d', 32), 'UTF8')), 'hex'), '00000000-0000-4000-8000-00000000000a', now() + interval '10 minutes');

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
-- An active phone
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","is_anonymous":true}';
set local role authenticated;

-- "select *" on purpose: a sixth column would make this fail.
select results_eq(
  'select * from public.get_device_line()',
  $$values ('10000000-0000-4000-8000-000000000001'::uuid, 'ecocash'::text,
            '08:00'::time, '17:30'::time, '{1,2,3}'::smallint[])$$,
  'an active phone gets five columns of its current line, and no other line');
select results_eq(
  'select id from public.devices order by id',
  array['20000000-0000-4000-8000-000000000001'::uuid,
        '20000000-0000-4000-8000-000000000006'::uuid],
  'a phone reads its own device rows, current and ended, and no others');
select is_empty(
  'select id from public.lines',
  'a phone cannot read the lines table, not even its own line');
select is_empty(
  'select id from public.owners',
  'a phone reads no owner');
select throws_ok(
  'select id from public.pairing_codes',
  '42501', null,
  'a phone cannot read pairing codes');

-- What a phone cannot change
select lives_ok(
  $$update public.lines set worker_name = 'Changed'$$,
  'a phone''s update of lines finds no row');
select lives_ok(
  $$update public.owners set display_name = 'Changed'$$,
  'a phone''s update of owners finds no row');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099906')$$,
  '42501', null,
  'a phone cannot add a line for its owner');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-0000000000a1', 'ecocash', '099906')$$,
  '23503', null,
  'a phone cannot add a line of its own: it has no owners row');
select throws_ok(
  $$insert into public.devices (line_id, auth_user_id, status, paired_at)
    values ('10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000000a1', 'active', now())$$,
  '42501', null,
  'a phone cannot add a device row directly');
select throws_ok(
  $$update public.devices set line_id = '10000000-0000-4000-8000-00000000000b'$$,
  '42501', null,
  'a phone cannot move itself to another line');
select throws_ok(
  $$insert into public.pairing_codes (line_id, code_hash, created_by, expires_at)
    values ('10000000-0000-4000-8000-000000000003', repeat('0', 64), '00000000-0000-4000-8000-00000000000a', now() + interval '10 minutes')$$,
  '42501', null,
  'a phone cannot add a pairing code directly');

-- The owner's functions, on the phone's own line and own device
select throws_ok(
  $$select public.create_pairing_code('10000000-0000-4000-8000-000000000001')$$,
  'P0001', 'line_not_found',
  'a phone cannot create a pairing code for its line');
select throws_ok(
  $$select public.archive_line('10000000-0000-4000-8000-000000000001')$$,
  'P0001', 'line_not_found',
  'a phone cannot archive its line');
select throws_ok(
  $$select public.unpair_device('20000000-0000-4000-8000-000000000001')$$,
  'P0001', 'device_not_found',
  'a phone cannot unpair itself');

reset role;
select is(
  pg_temp.all_rows(), (select content from rows_before),
  'after the phone''s attempts, every row is unchanged');

-- ---------------------------------------------------------------------------
-- A phone that has ended: no line, but it still reads its own device row, so
-- the app can learn that it has ended
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select is_empty(
  'select * from public.get_device_line()',
  'a replaced phone gets no line');
select results_eq(
  'select id, status from public.devices',
  $$values ('20000000-0000-4000-8000-000000000002'::uuid, 'replaced'::text)$$,
  'a replaced phone reads its own ended row, and not the phone that replaced it');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select results_eq(
  'select id from public.devices',
  array['20000000-0000-4000-8000-000000000003'::uuid],
  'the new phone does not read the phone it replaced');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a4","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select is_empty(
  'select * from public.get_device_line()',
  'an unpaired phone gets no line');
select results_eq(
  'select id, status from public.devices',
  $$values ('20000000-0000-4000-8000-000000000004'::uuid, 'unpaired'::text)$$,
  'an unpaired phone reads its own ended row, and no others');

-- Archiving, before and after
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a5","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select results_eq(
  'select id from public.get_device_line()',
  array['10000000-0000-4000-8000-000000000004'::uuid],
  'before archiving, the phone gets its line');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select lives_ok(
  $$select public.archive_line('10000000-0000-4000-8000-000000000004')$$,
  'the owner archives that line');

reset role;
create temp table rows_after_archiving as select pg_temp.all_rows() as content;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a5","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select is_empty(
  'select * from public.get_device_line()',
  'after archiving, the phone gets no line');
select results_eq(
  'select id, status from public.devices',
  $$values ('20000000-0000-4000-8000-000000000005'::uuid, 'unpaired'::text)$$,
  'after archiving, the phone reads its own ended row, and no others');

-- ---------------------------------------------------------------------------
-- An anonymous user that has never paired
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select is_empty('select id from public.owners', 'an unpaired anonymous user reads no owner');
select is_empty('select id from public.lines', 'an unpaired anonymous user reads no line');
select is_empty('select id from public.devices', 'an unpaired anonymous user reads no device');
select throws_ok(
  'select id from public.pairing_codes',
  '42501', null,
  'an unpaired anonymous user cannot read pairing codes');
select is_empty(
  'select * from public.get_device_line()',
  'an unpaired anonymous user gets no line');

-- ---------------------------------------------------------------------------
-- A token that does not say whether the user is anonymous. The code is good
-- and the user is anonymous in auth.users, so only the missing claim refuses.
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000c2","role":"authenticated"}';
set local role authenticated;
select throws_ok(
  $$select public.claim_pairing_code(repeat('d', 32), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'not_allowed',
  'a token without is_anonymous cannot claim a code');

-- ---------------------------------------------------------------------------
-- A signed-in role with no user id in the token
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"role":"authenticated","is_anonymous":true}';
set local role authenticated;
select is_empty('select id from public.owners', 'with no user id: no owner');
select is_empty('select id from public.lines', 'with no user id: no line');
select is_empty('select id from public.devices', 'with no user id: no device');
select throws_ok(
  $$select public.create_pairing_code('10000000-0000-4000-8000-000000000001')$$,
  'P0001', 'not_allowed',
  'with no user id: create_pairing_code refuses');
select throws_ok(
  $$select public.archive_line('10000000-0000-4000-8000-000000000001')$$,
  'P0001', 'not_allowed',
  'with no user id: archive_line refuses');
select throws_ok(
  $$select public.unpair_device('20000000-0000-4000-8000-000000000001')$$,
  'P0001', 'not_allowed',
  'with no user id: unpair_device refuses');
select throws_ok(
  $$select public.claim_pairing_code(repeat('d', 32), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'not_allowed',
  'with no user id: claim_pairing_code refuses, even with a good code');
select throws_ok(
  'select * from public.get_device_line()',
  'P0001', 'not_allowed',
  'with no user id: get_device_line refuses');

-- ---------------------------------------------------------------------------
-- Signed out (the anon role)
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"role":"anon"}';
set local role anon;
select throws_ok('select id from public.owners', '42501', null, 'signed out: owners is refused');
select throws_ok('select id from public.lines', '42501', null, 'signed out: lines is refused');
select throws_ok('select id from public.devices', '42501', null, 'signed out: devices is refused');
select throws_ok('select id from public.pairing_codes', '42501', null, 'signed out: pairing_codes is refused');
select throws_ok('select * from public.get_device_line()', '42501', null, 'signed out: functions are refused');

reset role;
select is(
  pg_temp.all_rows(), (select content from rows_after_archiving),
  'after everyone''s attempts, every row is unchanged');

-- ---------------------------------------------------------------------------
-- Rights, read from the database's own catalog. The checks that name no table
-- or function also cover anything a later task adds.
-- ---------------------------------------------------------------------------

select is_empty(
  $$select c.relname from pg_class c
    where c.relnamespace = 'public'::regnamespace
      and c.relkind in ('r', 'p') and not c.relrowsecurity$$,
  'every table in public has row-level security on');

-- 'a' is no action and 'r' is restrict: both refuse to delete a row that
-- another row still points to.
select is_empty(
  $$select conname from pg_constraint
    where contype = 'f' and connamespace = 'public'::regnamespace
      and confdeltype not in ('a', 'r')$$,
  'no foreign key in public deletes or empties other rows');

-- Grants on tables, views and sequences, and on single columns. Grantee 0 is
-- "public", which means every role.
select is_empty(
  $$select c.relname, a.privilege_type
    from pg_class c, aclexplode(c.relacl) a
    where c.relnamespace = 'public'::regnamespace
      and a.grantee in (0, 'anon'::regrole::oid)
    union all
    select c.relname || '.' || t.attname, a.privilege_type
    from pg_class c join pg_attribute t on t.attrelid = c.oid, aclexplode(t.attacl) a
    where c.relnamespace = 'public'::regnamespace
      and a.grantee in (0, 'anon'::regrole::oid)$$,
  'anon and public hold no right on anything in public');
select is_empty(
  $$select r.name, c.relname
    from pg_class c, (values ('anon'), ('authenticated'), ('service_role')) as r (name)
    where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
      and has_table_privilege(r.name, c.oid, 'DELETE, TRUNCATE')$$,
  'no API role can delete from or truncate any table');
-- Catalog names sort by their own rule ("C"), even as text. collate "default"
-- gives them the ordinary one, or results_eq cannot compare them.
select results_eq(
  $$select c.relname::text collate "default", a.privilege_type
    from pg_class c, aclexplode(c.relacl) a
    where c.relnamespace = 'public'::regnamespace
      and c.relname in ('owners', 'lines', 'devices', 'pairing_codes')
      and a.grantee = 'authenticated'::regrole
    order by 1, 2$$,
  $$values ('devices'::text, 'SELECT'::text), ('lines', 'SELECT'), ('owners', 'SELECT')$$,
  'signed-in users hold only SELECT on whole tables; the rest is by column');
select results_eq(
  $$select c.relname::text collate "default", a.privilege_type,
           string_agg(t.attname::text, ',' order by t.attname::text)
             collate "default"
    from pg_class c
    join pg_attribute t on t.attrelid = c.oid,
         aclexplode(t.attacl) a
    where c.relnamespace = 'public'::regnamespace
      and c.relname in ('owners', 'lines', 'devices', 'pairing_codes')
      and a.grantee = 'authenticated'::regrole
    group by 1, 2 order by 1, 2$$,
  $$values
    ('lines'::text, 'INSERT'::text, 'agent_name,close_time,line_code,open_days,open_time,operating_address,owner_id,provider,worker_name'::text),
    ('lines', 'UPDATE', 'agent_name,close_time,line_code,open_days,open_time,operating_address,worker_name'),
    ('owners', 'INSERT', 'display_name,id'),
    ('owners', 'UPDATE', 'display_name')$$,
  'signed-in users can write exactly the approved columns');
select is_empty(
  $$select c.relname
    from pg_class c, aclexplode(c.relacl) a
    where c.relnamespace = 'public'::regnamespace
      and c.relname in ('owners', 'lines', 'devices', 'pairing_codes')
      and a.grantee = 'service_role'::regrole$$,
  'the server key holds no right on these four tables');

select is_empty(
  $$select p.oid::regprocedure from pg_proc p
    where p.pronamespace in ('public'::regnamespace, 'internal'::regnamespace)
      and has_function_privilege('anon', p.oid, 'EXECUTE')$$,
  'anon can run no function in public or internal');
select is_empty(
  $$select p.oid::regprocedure from pg_proc p
    where p.pronamespace in ('public'::regnamespace, 'internal'::regnamespace)
      and has_function_privilege('public', p.oid, 'EXECUTE')$$,
  'no function in public or internal is open to every role');
select results_eq(
  $$select p.proname::text collate "default" from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname in ('archive_line', 'claim_pairing_code', 'create_pairing_code',
                        'get_device_line', 'unpair_device')
      and has_function_privilege('authenticated', p.oid, 'EXECUTE')
    order by 1$$,
  array['archive_line', 'claim_pairing_code', 'create_pairing_code',
        'get_device_line', 'unpair_device'],
  'signed-in users can run the five functions');
select is_empty(
  $$select p.oid::regprocedure from pg_proc p
    where p.pronamespace in ('public'::regnamespace, 'internal'::regnamespace)
      and p.prosecdef
      and not ('search_path=""' = any (coalesce(p.proconfig, '{}')))$$,
  'every security-definer function has an empty search_path');
select ok(
  not has_schema_privilege('anon', 'internal', 'USAGE'),
  'anon cannot use the internal schema');

select * from finish();

rollback;
