-- Pairing: creating a code, claiming it, replacing and unpairing a phone, and
-- what archiving a line does to its phone and codes.
--
-- Everything runs in one transaction that is rolled back, so nothing is kept.
-- All data is invented. Line codes come from the reserved range 099900-099999.
--
-- Times: now() stands still for the whole transaction, so "later than now()"
-- is true only for a time taken from the real clock (clock_timestamp()).
--
-- Codes and device ids are passed between steps in settings named test.*,
-- which end with the transaction.
--
-- One connection cannot show two users waiting for each other. These tests
-- prove the rules and the indexes; the waiting is checked by hand.

begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(62);

-- ---------------------------------------------------------------------------
-- Invented data: one owner with five lines, one ordinary user, three phones
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  ('00000000-0000-4000-8000-00000000000a', 'authenticated', 'authenticated', 'owner-a@example.test', false),
  ('00000000-0000-4000-8000-0000000000e1', 'authenticated', 'authenticated', 'not-an-owner@example.test', false),
  ('00000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a3', 'authenticated', 'authenticated', null, true);

insert into public.owners (id, display_name) values
  ('00000000-0000-4000-8000-00000000000a', 'Owner A');

insert into public.lines (id, owner_id, provider, line_code, archived_at) values
  ('10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099901', null),
  ('10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099902', null),
  -- archived, but with an open code (added below)
  ('10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099903', now()),
  -- with a code that expired 10 minutes ago
  ('10000000-0000-4000-8000-000000000004', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099904', null),
  -- with a code that expires while this transaction runs
  ('10000000-0000-4000-8000-000000000005', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099905', null);

create function pg_temp.hash_of(p_code text) returns text
language sql as $$ select encode(sha256(convert_to(p_code, 'UTF8')), 'hex'); $$;

-- Line 3's code is open and unexpired, which archive_line never leaves behind.
-- Only the "line is archived" check can refuse it.
insert into public.pairing_codes (line_id, code_hash, created_by, created_at, expires_at) values
  ('10000000-0000-4000-8000-000000000003', pg_temp.hash_of(repeat('a', 32)), '00000000-0000-4000-8000-00000000000a', now(), now() + interval '10 minutes'),
  ('10000000-0000-4000-8000-000000000004', pg_temp.hash_of(repeat('b', 32)), '00000000-0000-4000-8000-00000000000a', now() - interval '20 minutes', now() - interval '10 minutes'),
  ('10000000-0000-4000-8000-000000000005', pg_temp.hash_of(repeat('c', 32)), '00000000-0000-4000-8000-00000000000a', now(), now() + interval '1 microsecond');

-- ---------------------------------------------------------------------------
-- Creating codes
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;

select lives_ok(
  $$select set_config('test.code_1', public.create_pairing_code('10000000-0000-4000-8000-000000000001'), true)$$,
  'the owner creates a code for line 1');
select matches(
  current_setting('test.code_1', true), '^[0-9a-f]{32}$',
  'a code is 32 hex characters');

reset role;
select results_eq(
  $$select code_hash, created_by, used_at, used_by_device, cancelled_at
    from public.pairing_codes where line_id = '10000000-0000-4000-8000-000000000001'$$,
  $$values (pg_temp.hash_of(current_setting('test.code_1', true)),
            '00000000-0000-4000-8000-00000000000a'::uuid,
            null::timestamptz, null::uuid, null::timestamptz)$$,
  'the code is stored as its SHA-256 hash, open and unused');
select ok(
  (select expires_at > now() + interval '10 minutes'
      and expires_at <= clock_timestamp() + interval '10 minutes'
   from public.pairing_codes where line_id = '10000000-0000-4000-8000-000000000001'),
  'the code expires 10 minutes after the real time it was made');
set local role authenticated;

select lives_ok(
  $$select set_config('test.code_2', public.create_pairing_code('10000000-0000-4000-8000-000000000001'), true)$$,
  'the owner creates a second code for line 1');
select isnt(
  current_setting('test.code_2', true), current_setting('test.code_1', true),
  'the second code is different');
select lives_ok(
  $$select set_config('test.code_line_2', public.create_pairing_code('10000000-0000-4000-8000-000000000002'), true)$$,
  'the owner creates a code for line 2');
select throws_ok(
  $$select public.create_pairing_code('10000000-0000-4000-8000-000000000003')$$,
  'P0001', 'line_archived',
  'no code can be created for an archived line');

reset role;
select ok(
  (select cancelled_at > now() from public.pairing_codes
   where code_hash = pg_temp.hash_of(current_setting('test.code_1', true))),
  'the second code cancelled the first');
select results_eq(
  $$select code_hash from public.pairing_codes
    where line_id = '10000000-0000-4000-8000-000000000001'
      and used_at is null and cancelled_at is null$$,
  $$values (pg_temp.hash_of(current_setting('test.code_2', true)))$$,
  'only the newest code for line 1 is open, and line 2''s code did not cancel it');
select throws_ok(
  $$insert into public.pairing_codes (line_id, code_hash, created_by, expires_at)
    values ('10000000-0000-4000-8000-000000000001', repeat('0', 64),
            '00000000-0000-4000-8000-00000000000a', now() + interval '10 minutes')$$,
  '23505', null,
  'the database itself allows only one open code per line');

-- ---------------------------------------------------------------------------
-- Codes that do not work: always the same error
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","is_anonymous":true}';
set local role authenticated;

select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_1', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'a code replaced by a newer one fails');
select throws_ok(
  $$select public.claim_pairing_code(repeat('0', 32), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'a wrong code fails with the same error');
select throws_ok(
  $$select public.claim_pairing_code('', 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'an empty code fails with the same error');
select throws_ok(
  $$select public.claim_pairing_code(null, 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'a missing code fails with the same error');
select throws_ok(
  $$select public.claim_pairing_code(repeat('b', 32), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'an expired code fails with the same error');
select throws_ok(
  $$select public.claim_pairing_code(repeat('c', 32), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'a code that expired after the transaction began fails with the same error');
select throws_ok(
  $$select public.claim_pairing_code(repeat('a', 32), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'an open code on an archived line fails with the same error');

reset role;
select ok(
  not exists (select 1 from public.devices)
  and not exists (select 1 from public.pairing_codes where used_at is not null),
  'the failed claims paired no phone and used no code');

-- ---------------------------------------------------------------------------
-- A claim that works
-- ---------------------------------------------------------------------------

set local role authenticated;
select lives_ok(
  $$select set_config('test.device_1',
      public.claim_pairing_code(current_setting('test.code_2', true), 'Invented Phone', '10', '1.0.0')::text, true)$$,
  'phone 1 claims line 1''s open code');

reset role;
select results_eq(
  $$select id::text, line_id, auth_user_id, status, ended_at, device_model, android_version, app_version
    from public.devices$$,
  $$values (current_setting('test.device_1', true),
            '10000000-0000-4000-8000-000000000001'::uuid,
            '00000000-0000-4000-8000-0000000000a1'::uuid,
            'active'::text, null::timestamptz,
            'Invented Phone'::text, '10'::text, '1.0.0'::text)$$,
  'the claim made one active device, and returned its id');
select ok(
  (select paired_at > now() from public.devices
   where id::text = current_setting('test.device_1', true)),
  'paired_at comes from the real clock');
select ok(
  (select used_at > now() and cancelled_at is null
      and used_by_device::text = current_setting('test.device_1', true)
   from public.pairing_codes
   where code_hash = pg_temp.hash_of(current_setting('test.code_2', true))),
  'the code is marked used, by that device');

set local role authenticated;
select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_2', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'already_paired',
  'phone 1 sending the same claim again is told it is already paired');
select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_line_2', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'already_paired',
  'an active phone cannot claim another line''s code');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_2', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'another phone cannot claim a used code');

-- ---------------------------------------------------------------------------
-- Who cannot claim, even with a good code
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select lives_ok(
  $$select set_config('test.code_3', public.create_pairing_code('10000000-0000-4000-8000-000000000001'), true)$$,
  'the owner creates a third code for line 1');
select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_3', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'not_allowed',
  'an owner cannot claim a code');

-- The token says anonymous, so only the check for an owners row can refuse.
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_3', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'not_allowed',
  'an owner with an old anonymous token cannot claim a code');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000e1","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_3', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'not_allowed',
  'a user who is not anonymous cannot claim a code');

-- ---------------------------------------------------------------------------
-- Replacing a phone
-- ---------------------------------------------------------------------------

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a2","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select lives_ok(
  $$select set_config('test.device_2',
      public.claim_pairing_code(current_setting('test.code_3', true),
        repeat('m', 150), repeat('v', 150), repeat('p', 150))::text, true)$$,
  'phone 2 claims line 1''s third code, with very long phone details');

reset role;
select ok(
  (select o.status = 'replaced' and o.ended_at = n.paired_at and o.ended_at > now()
   from public.devices o, public.devices n
   where o.id::text = current_setting('test.device_1', true)
     and n.id::text = current_setting('test.device_2', true)),
  'phone 1 is replaced, ending at the exact time phone 2 is paired');
select results_eq(
  $$select id::text from public.devices
    where line_id = '10000000-0000-4000-8000-000000000001' and status = 'active'$$,
  $$values (current_setting('test.device_2', true))$$,
  'phone 2 is the only active phone on line 1');
select results_eq(
  $$select device_model, android_version, app_version from public.devices
    where id::text = current_setting('test.device_2', true)$$,
  $$values (repeat('m', 100), repeat('v', 100), repeat('p', 100))$$,
  'long phone details are cut to 100 characters, not refused');
select throws_ok(
  $$insert into public.devices (line_id, auth_user_id, status, paired_at)
    values ('10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a3', 'active', now())$$,
  '23505', null,
  'the database itself allows only one active phone per line');
select throws_ok(
  $$insert into public.devices (line_id, auth_user_id, status, paired_at)
    values ('10000000-0000-4000-8000-000000000004', '00000000-0000-4000-8000-0000000000a2', 'active', now())$$,
  '23505', null,
  'the database itself allows a phone only one active line');

-- The checks on the tables, which hold even if a function has a bug. Each bad
-- change breaks one rule only. Here device 1 is replaced, device 2 is active,
-- code 2 is used and line 2's code is open.
select throws_ok(
  $$update public.pairing_codes set cancelled_at = now()
    where code_hash = pg_temp.hash_of(current_setting('test.code_2', true))$$,
  '23514', null,
  'a used code cannot also be cancelled');
select throws_ok(
  $$update public.pairing_codes set used_at = now()
    where code_hash = pg_temp.hash_of(current_setting('test.code_line_2', true))$$,
  '23514', null,
  'a code cannot be used without a device');
select throws_ok(
  $$update public.pairing_codes set used_by_device = current_setting('test.device_2', true)::uuid
    where code_hash = pg_temp.hash_of(current_setting('test.code_line_2', true))$$,
  '23514', null,
  'a code cannot have a device without a used time');
select throws_ok(
  $$update public.devices set ended_at = now()
    where id::text = current_setting('test.device_2', true)$$,
  '23514', null,
  'an active phone cannot have an end time');
select throws_ok(
  $$update public.devices set ended_at = null
    where id::text = current_setting('test.device_1', true)$$,
  '23514', null,
  'an ended phone must have an end time');
select throws_ok(
  $$update public.devices set status = 'lost'
    where id::text = current_setting('test.device_1', true)$$,
  '23514', null,
  'an unknown device status is rejected');

-- Phone 1 has ended, so it may pair again. Its refused claim above must not
-- have used up line 2's code.
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select lives_ok(
  $$select set_config('test.device_3',
      public.claim_pairing_code(current_setting('test.code_line_2', true), 'Invented Phone', '10', '1.0.0')::text, true)$$,
  'a replaced phone can pair again, with line 2');

reset role;
select results_eq(
  $$select line_id, status from public.devices
    where auth_user_id = '00000000-0000-4000-8000-0000000000a1' order by paired_at$$,
  $$values ('10000000-0000-4000-8000-000000000001'::uuid, 'replaced'::text),
           ('10000000-0000-4000-8000-000000000002'::uuid, 'active'::text)$$,
  'pairing again adds a row and keeps the old one');

-- ---------------------------------------------------------------------------
-- Unpairing
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select lives_ok(
  $$select public.unpair_device(current_setting('test.device_2', true)::uuid)$$,
  'the owner unpairs phone 2');

reset role;
select ok(
  (select status = 'unpaired' and ended_at > now() from public.devices
   where id::text = current_setting('test.device_2', true)),
  'phone 2 is unpaired, with an end time from the real clock');
select results_eq(
  $$select id::text from public.devices where status = 'active'$$,
  $$values (current_setting('test.device_3', true))$$,
  'the phone on line 2 is still active');

-- The two ended rows of line 1, compared again at the end of the file.
create function pg_temp.ended_rows() returns jsonb
language sql as $$
  select jsonb_agg(to_jsonb(d) order by d.id) from public.devices d
  where d.id::text in (current_setting('test.device_1', true), current_setting('test.device_2', true));
$$;
create temp table ended_before as select pg_temp.ended_rows() as content;

set local role authenticated;
select lives_ok(
  $$select public.unpair_device(current_setting('test.device_2', true)::uuid)$$,
  'unpairing an unpaired phone is not an error');
select lives_ok(
  $$select public.unpair_device(current_setting('test.device_1', true)::uuid)$$,
  'unpairing a replaced phone is not an error');

reset role;
select is(
  pg_temp.ended_rows(), (select content from ended_before),
  'neither changed anything: the first status and end time stay');

-- ---------------------------------------------------------------------------
-- Archiving a line with an active phone and an open code
-- ---------------------------------------------------------------------------

set local role authenticated;
select lives_ok(
  $$select set_config('test.code_line_2b', public.create_pairing_code('10000000-0000-4000-8000-000000000002'), true)$$,
  'the owner creates another code for line 2');
select lives_ok(
  $$select set_config('test.code_4', public.create_pairing_code('10000000-0000-4000-8000-000000000001'), true)$$,
  'the owner creates a fourth code for line 1');
select lives_ok(
  $$select public.archive_line('10000000-0000-4000-8000-000000000002')$$,
  'the owner archives line 2');

reset role;
select ok(
  (select d.status = 'unpaired' and d.ended_at = l.archived_at and l.archived_at > now()
   from public.devices d join public.lines l on l.id = d.line_id
   where d.id::text = current_setting('test.device_3', true)),
  'its phone is unpaired, ending at the exact time of archiving');
select ok(
  (select cancelled_at > now() and used_at is null from public.pairing_codes
   where code_hash = pg_temp.hash_of(current_setting('test.code_line_2b', true))),
  'its open code is cancelled');
select ok(
  (select cancelled_at is null and used_at is null from public.pairing_codes
   where code_hash = pg_temp.hash_of(current_setting('test.code_4', true))),
  'line 1''s open code is not touched');

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a3","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select throws_ok(
  $$select public.claim_pairing_code(current_setting('test.code_line_2b', true), 'Invented Phone', '10', '1.0.0')$$,
  'P0001', 'pairing_code_invalid',
  'a code made before archiving no longer works');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select lives_ok(
  $$select public.claim_pairing_code(current_setting('test.code_4', true), 'Invented Phone', '10', '1.0.0')$$,
  'the phone of an archived line can pair with another line');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select lives_ok(
  $$select public.archive_line('10000000-0000-4000-8000-000000000001')$$,
  'the owner archives line 1, which has two ended phones and one active');

reset role;
select results_eq(
  'select count(*) from public.devices where status = ''active''',
  array[0::bigint],
  'no phone is active any more');
select is(
  pg_temp.ended_rows(), (select content from ended_before),
  'a later claim and archiving left the earlier ended phones as they were');

-- ---------------------------------------------------------------------------
-- The plain codes are stored nowhere
-- ---------------------------------------------------------------------------

select ok(
  (select bool_and(c.code ~ '^[0-9a-f]{32}$' and strpos(a.content, c.code) = 0)
   from (values (current_setting('test.code_1', true)),
                (current_setting('test.code_2', true)),
                (current_setting('test.code_3', true)),
                (current_setting('test.code_4', true)),
                (current_setting('test.code_line_2', true)),
                (current_setting('test.code_line_2b', true))) as c (code),
        (select concat(
           (select jsonb_agg(to_jsonb(o)) from public.owners o),
           (select jsonb_agg(to_jsonb(l)) from public.lines l),
           (select jsonb_agg(to_jsonb(d)) from public.devices d),
           (select jsonb_agg(to_jsonb(p)) from public.pairing_codes p)) as content) as a),
  'none of the six codes made here appears in any column of the four tables');

select * from finish();

rollback;
