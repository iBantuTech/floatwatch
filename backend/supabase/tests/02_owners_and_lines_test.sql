-- Owners and lines: what an owner can and cannot do with their own row and
-- their own lines, including archiving. (Reaching another owner's data is in
-- 01; what archiving does to the phone and its codes is in 03.)
--
-- Everything runs in one transaction that is rolled back, so nothing is kept.
-- All data is invented. Line codes come only from the reserved ranges:
--   5 digits 09990-09999, 6 digits 099900-099999,
--   7 digits 0999000-0999999, 8 digits 09990000-09999999.
-- The rejected codes 0999 and 099900000 are outside them on purpose: they
-- prove that 4 and 9 digits are refused.
--
-- Error codes used below:
--   42501  not allowed (no right to the column or table, or a policy refused)
--   23514  a check on the table refused the value
--   23505  a unique index refused a second copy

begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(68);

-- ---------------------------------------------------------------------------
-- Invented data
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  -- A: a new user, who becomes an owner in this test
  ('00000000-0000-4000-8000-00000000000a', 'authenticated', 'authenticated', 'owner-a@example.test', false),
  -- F: already an owner, with a line that has had two phones
  ('00000000-0000-4000-8000-00000000000f', 'authenticated', 'authenticated', 'owner-f@example.test', false),
  -- anonymous, never paired
  ('00000000-0000-4000-8000-0000000000c1', 'authenticated', 'authenticated', null, true),
  -- phone accounts later turned into normal accounts: one active, one ended
  ('00000000-0000-4000-8000-0000000000d1', 'authenticated', 'authenticated', 'was-phone-1@example.test', false),
  ('00000000-0000-4000-8000-0000000000d2', 'authenticated', 'authenticated', 'was-phone-2@example.test', false),
  -- an ordinary user, whose token will leave out is_anonymous
  ('00000000-0000-4000-8000-0000000000e2', 'authenticated', 'authenticated', 'no-claim@example.test', false),
  -- the phone on A's line
  ('00000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', null, true);

insert into public.owners (id, display_name) values
  ('00000000-0000-4000-8000-00000000000f', 'Owner F');

insert into public.lines (id, owner_id, provider, line_code) values
  ('10000000-0000-4000-8000-00000000000f', '00000000-0000-4000-8000-00000000000f', 'ecocash', '099904');

insert into public.devices (id, line_id, auth_user_id, status, paired_at, ended_at) values
  ('20000000-0000-4000-8000-0000000000d1', '10000000-0000-4000-8000-00000000000f', '00000000-0000-4000-8000-0000000000d1', 'active', now(), null),
  ('20000000-0000-4000-8000-0000000000d2', '10000000-0000-4000-8000-00000000000f', '00000000-0000-4000-8000-0000000000d2', 'unpaired', now() - interval '1 day', now());

-- One line and its phones as one value. Called as postgres only.
create function pg_temp.line_state(p_line_id uuid) returns jsonb
language sql as $$
  select jsonb_build_object(
    'line',    (select to_jsonb(l) from public.lines l where l.id = p_line_id),
    'devices', (select jsonb_agg(to_jsonb(d) order by d.id) from public.devices d where d.line_id = p_line_id)
  );
$$;

-- ---------------------------------------------------------------------------
-- The owner's own row
-- ---------------------------------------------------------------------------

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;

select throws_ok(
  $$insert into public.owners (id, display_name, created_at)
    values ('00000000-0000-4000-8000-00000000000a', 'Owner A', now())$$,
  '42501', null,
  'a new owner cannot choose created_at');
select lives_ok(
  $$insert into public.owners (id, display_name)
    values ('00000000-0000-4000-8000-00000000000a', 'Owner A')$$,
  'a user who is not anonymous adds their own owners row');
select results_eq(
  'select display_name from public.owners',
  array['Owner A'],
  'the owner reads their own row');
select lives_ok(
  $$update public.owners set display_name = 'Owner A2'
    where id = '00000000-0000-4000-8000-00000000000a'$$,
  'the owner changes their display name');
select results_eq(
  'select display_name from public.owners',
  array['Owner A2'],
  'the new display name is saved');
select throws_ok(
  $$update public.owners set id = '00000000-0000-4000-8000-0000000000c1'$$,
  '42501', null,
  'the owner cannot change their id');
select throws_ok(
  'update public.owners set created_at = now()',
  '42501', null,
  'the owner cannot change created_at');
select throws_ok(
  'delete from public.owners',
  '42501', null,
  'the owner cannot delete their row');
select throws_ok(
  $$update public.owners set display_name = '   '$$,
  '23514', null,
  'a blank display name is rejected');
select throws_ok(
  $$update public.owners set display_name = repeat('a', 101)$$,
  '23514', null,
  'a display name of 101 characters is rejected');
select lives_ok(
  $$update public.owners set display_name = repeat('a', 100)$$,
  'a display name of 100 characters is accepted');

-- Who cannot become an owner
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated","is_anonymous":true}';
set local role authenticated;
select throws_ok(
  $$insert into public.owners (id, display_name)
    values ('00000000-0000-4000-8000-0000000000c1', 'Not allowed')$$,
  '42501', null,
  'an anonymous user cannot become an owner');

-- These two are not anonymous any more, so only the device row can stop them.
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000d1","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select throws_ok(
  $$insert into public.owners (id, display_name)
    values ('00000000-0000-4000-8000-0000000000d1', 'Not allowed')$$,
  '42501', null,
  'a user with an active phone cannot become an owner');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000d2","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select throws_ok(
  $$insert into public.owners (id, display_name)
    values ('00000000-0000-4000-8000-0000000000d2', 'Not allowed')$$,
  '42501', null,
  'a user with an ended phone cannot become an owner');

-- The token leaves out is_anonymous, and nothing else is wrong with this user.
reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-0000000000e2","role":"authenticated"}';
set local role authenticated;
select throws_ok(
  $$insert into public.owners (id, display_name)
    values ('00000000-0000-4000-8000-0000000000e2', 'Not allowed')$$,
  '42501', null,
  'a user whose token does not say is_anonymous cannot become an owner');

-- ---------------------------------------------------------------------------
-- Adding and editing lines
-- ---------------------------------------------------------------------------

-- A line with a known id and a phone. Added as postgres, because an owner can
-- neither choose a line's id nor add a phone directly.
reset role;
insert into public.lines (id, owner_id, provider, line_code) values
  ('10000000-0000-4000-8000-00000000000a', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099901');
insert into public.devices (id, line_id, auth_user_id, status, paired_at) values
  ('20000000-0000-4000-8000-00000000000a', '10000000-0000-4000-8000-00000000000a', '00000000-0000-4000-8000-0000000000a1', 'active', now());

set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;

select lives_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099902')$$,
  'the owner adds a line');
select results_eq(
  $$select open_time, close_time, open_days, archived_at
    from public.lines where line_code = '099902'$$,
  $$values ('07:00'::time, '19:00'::time, '{1,2,3,4,5,6}'::smallint[], null::timestamptz)$$,
  'a new line opens 07:00 to 19:00, Monday to Saturday, and is not archived');
select lives_ok(
  $$update public.lines
    set line_code = '099903', agent_name = 'Agent One', worker_name = 'Worker One',
        operating_address = '1 Invented Road', open_time = '08:00', close_time = '17:30',
        open_days = '{1,2,3}'
    where line_code = '099902'$$,
  'the owner edits every column they may edit');
select results_eq(
  $$select agent_name, worker_name, operating_address, open_time, close_time, open_days
    from public.lines where line_code = '099903'$$,
  $$values ('Agent One'::text, 'Worker One'::text, '1 Invented Road'::text,
            '08:00'::time, '17:30'::time, '{1,2,3}'::smallint[])$$,
  'the edits are saved');
select lives_ok(
  $$update public.lines set line_code = '099905' where line_code = '099901'$$,
  'the owner corrects a line code');
select results_eq(
  $$select id from public.lines where line_code = '099905'$$,
  array['10000000-0000-4000-8000-00000000000a'::uuid],
  'a corrected line code keeps the same line id');

-- Columns the owner can never change
select throws_ok(
  $$update public.lines set id = gen_random_uuid() where line_code = '099905'$$,
  '42501', null,
  'the owner cannot change a line''s id');
select throws_ok(
  $$update public.lines set owner_id = '00000000-0000-4000-8000-00000000000f'
    where line_code = '099905'$$,
  '42501', null,
  'the owner cannot give a line to another owner');
select throws_ok(
  $$update public.lines set created_at = now() where line_code = '099905'$$,
  '42501', null,
  'the owner cannot change created_at');
select throws_ok(
  $$update public.lines set archived_at = now() where line_code = '099905'$$,
  '42501', null,
  'the owner cannot set archived_at directly');
select throws_ok(
  $$update public.lines set provider = 'ecocash' where line_code = '099905'$$,
  '42501', null,
  'the owner cannot change the provider');

-- Columns the owner cannot choose for a new line
select throws_ok(
  $$insert into public.lines (id, owner_id, provider, line_code)
    values (gen_random_uuid(), '00000000-0000-4000-8000-00000000000a', 'ecocash', '099906')$$,
  '42501', null,
  'the owner cannot choose a new line''s id');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code, created_at)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099906', now())$$,
  '42501', null,
  'the owner cannot choose a new line''s created_at');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code, archived_at)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099906', now())$$,
  '42501', null,
  'the owner cannot add a line that is already archived');

select throws_ok(
  $$delete from public.lines where line_code = '099905'$$,
  '42501', null,
  'the owner cannot delete a line');

-- ---------------------------------------------------------------------------
-- Line codes
-- ---------------------------------------------------------------------------

select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '0999')$$,
  '23514', null,
  'a line code of 4 digits is rejected');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099900000')$$,
  '23514', null,
  'a line code of 9 digits is rejected');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099 910')$$,
  '23514', null,
  'a line code with a space inside is rejected');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', ' 099910')$$,
  '23514', null,
  'a line code with a space in front is rejected');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '09991A')$$,
  '23514', null,
  'a line code with a letter is rejected');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '')$$,
  '23514', null,
  'an empty line code is rejected');
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', E'099910\n')$$,
  '23514', null,
  'a line code with a line break after it is rejected');

select lives_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '09990')$$,
  'a line code of 5 digits is accepted');
select lives_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '0999000')$$,
  'a line code of 7 digits is accepted');
select lives_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '09990000')$$,
  'a line code of 8 digits is accepted');
select results_eq(
  $$select line_code from public.lines
    where length(line_code) in (5, 7, 8) order by length(line_code)$$,
  array['09990', '0999000', '09990000'],
  'the leading zero is kept');

select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'other', '099910')$$,
  '23514', null,
  'an unknown provider is rejected');

select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099905')$$,
  '23505', null,
  'the same owner cannot add a second live line with the same code');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000f","role":"authenticated","is_anonymous":false}';
set local role authenticated;
select throws_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000f', 'ecocash', '099905')$$,
  '23505', null,
  'another owner cannot add a live line with the same code');

reset role;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated","is_anonymous":false}';
set local role authenticated;

-- ---------------------------------------------------------------------------
-- Operating days and hours, and text lengths
-- ---------------------------------------------------------------------------

select throws_ok(
  $$update public.lines set open_days = '{0,1}' where line_code = '099905'$$,
  '23514', null,
  'open_days rejects 0');
select throws_ok(
  $$update public.lines set open_days = '{1,8}' where line_code = '099905'$$,
  '23514', null,
  'open_days rejects 8');
select throws_ok(
  $$update public.lines set open_days = '{}' where line_code = '099905'$$,
  '23514', null,
  'open_days rejects an empty list');
select throws_ok(
  $$update public.lines set open_days = '{1,null}' where line_code = '099905'$$,
  '23514', null,
  'open_days rejects a missing day inside the list');
select lives_ok(
  $$update public.lines set open_days = '{7}' where line_code = '099905'$$,
  'open_days accepts Sunday only');

select throws_ok(
  $$update public.lines set open_time = '08:00', close_time = '08:00'
    where line_code = '099905'$$,
  '23514', null,
  'the same opening and closing time is rejected');
select lives_ok(
  $$update public.lines set open_time = '18:00', close_time = '02:00'
    where line_code = '099905'$$,
  'closing after midnight is accepted');
select lives_ok(
  $$update public.lines set open_time = '00:00', close_time = '23:59'
    where line_code = '099905'$$,
  'open all day, 00:00 to 23:59, is accepted');

select throws_ok(
  $$update public.lines set agent_name = repeat('a', 101) where line_code = '099905'$$,
  '23514', null,
  'an agent name of 101 characters is rejected');
select throws_ok(
  $$update public.lines set worker_name = repeat('a', 101) where line_code = '099905'$$,
  '23514', null,
  'a worker name of 101 characters is rejected');
select throws_ok(
  $$update public.lines set operating_address = repeat('a', 201) where line_code = '099905'$$,
  '23514', null,
  'an operating address of 201 characters is rejected');
select lives_ok(
  $$update public.lines
    set agent_name = repeat('a', 100), worker_name = repeat('a', 100),
        operating_address = repeat('a', 200)
    where line_code = '099905'$$,
  'names of 100 characters and an address of 200 are accepted');
select lives_ok(
  $$update public.lines
    set agent_name = null, worker_name = null, operating_address = null
    where line_code = '099905'$$,
  'both names and the address may be left empty');

-- ---------------------------------------------------------------------------
-- Archiving: an archived line is read-only, but stays readable
-- ---------------------------------------------------------------------------

select lives_ok(
  $$select public.archive_line('10000000-0000-4000-8000-00000000000a')$$,
  'the owner archives a line');

reset role;
-- now() stands still for the whole transaction; only the real clock
-- (clock_timestamp()) gives a later time. If archive_line used now(), a second
-- archive would write the same time again and "keeps the first" below would
-- pass without proving anything.
select ok(
  (select l.archived_at > now() and d.ended_at > now()
   from public.lines l join public.devices d on d.line_id = l.id
   where l.id = '10000000-0000-4000-8000-00000000000a'),
  'the archive time and the phone''s end time come from the real clock');
create temp table after_archiving as
  select pg_temp.line_state('10000000-0000-4000-8000-00000000000a') as content;
set local role authenticated;

select results_eq(
  'select id from public.lines where archived_at is not null',
  array['10000000-0000-4000-8000-00000000000a'::uuid],
  'the owner still reads the archived line');
select results_eq(
  $$select id from public.devices
    where line_id = '10000000-0000-4000-8000-00000000000a'$$,
  array['20000000-0000-4000-8000-00000000000a'::uuid],
  'the owner still reads the archived line''s phone');

-- The policy finds no row to update, which is not an error, so the row itself
-- is checked as postgres afterwards.
select lives_ok(
  $$update public.lines
    set line_code = '099907', agent_name = 'Changed', worker_name = 'Changed',
        operating_address = 'Changed', open_time = '09:00', close_time = '10:00',
        open_days = '{2}'
    where id = '10000000-0000-4000-8000-00000000000a'$$,
  'the owner''s edit of an archived line finds no row');
select throws_ok(
  $$update public.lines set archived_at = null
    where id = '10000000-0000-4000-8000-00000000000a'$$,
  '42501', null,
  'the owner cannot clear archived_at');

reset role;
select is(
  pg_temp.line_state('10000000-0000-4000-8000-00000000000a'),
  (select content from after_archiving),
  'the archived line is unchanged after the owner''s edit');
set local role authenticated;

-- The function reads the real clock, which has moved on since the first call,
-- so writing the times again would show here.
select lives_ok(
  $$select public.archive_line('10000000-0000-4000-8000-00000000000a')$$,
  'archiving an archived line is not an error');

reset role;
select is(
  pg_temp.line_state('10000000-0000-4000-8000-00000000000a'),
  (select content from after_archiving),
  'archiving again keeps the first archived_at and ended_at');
set local role authenticated;

select lives_ok(
  $$insert into public.lines (owner_id, provider, line_code)
    values ('00000000-0000-4000-8000-00000000000a', 'ecocash', '099905')$$,
  'the code of an archived line can be used for a new line');
select results_eq(
  $$select archived_at is null from public.lines
    where line_code = '099905' order by 1$$,
  array[false, true],
  'the archived line and the new live line exist side by side');

reset role;
select * from finish();

rollback;
