-- Unknown messages: which skeletons may be stored, how a format is recognised
-- on another line (its fingerprint), and when support is alerted.
--
-- Everything runs in one transaction that is rolled back, so nothing is kept.
-- All data is invented. Line codes come from the reserved range 099900-099999.
--
-- The skeleton guard is a second lock behind the phone's masking. It stops
-- every digit except 9, so no real number can be stored. It cannot recognise a
-- name written in plain letters: only the phone's masking removes those.
--
-- Non-ASCII characters are written as chr(...), so this file stays ASCII.

begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(71);

-- ---------------------------------------------------------------------------
-- Invented data: owner A with lines 1 and 2, owner B with line 3
-- ---------------------------------------------------------------------------

insert into auth.users (id, aud, role, email, is_anonymous) values
  ('00000000-0000-4000-8000-00000000000a', 'authenticated', 'authenticated', 'owner-a@example.test', false),
  ('00000000-0000-4000-8000-00000000000b', 'authenticated', 'authenticated', 'owner-b@example.test', false),
  ('00000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', null, true),
  ('00000000-0000-4000-8000-0000000000a3', 'authenticated', 'authenticated', null, true);

insert into public.owners (id, display_name) values
  ('00000000-0000-4000-8000-00000000000a', 'Owner A'),
  ('00000000-0000-4000-8000-00000000000b', 'Owner B');

insert into public.lines (id, owner_id, provider, line_code) values
  ('10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099901'),
  ('10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-00000000000a', 'ecocash', '099902'),
  ('10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-00000000000b', 'ecocash', '099903');

insert into public.devices (id, line_id, auth_user_id, status, paired_at) values
  ('20000000-0000-4000-8000-000000000001', '10000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-0000000000a1', 'active', now() - interval '10 days'),
  ('20000000-0000-4000-8000-000000000002', '10000000-0000-4000-8000-000000000002', '00000000-0000-4000-8000-0000000000a2', 'active', now() - interval '10 days'),
  ('20000000-0000-4000-8000-000000000003', '10000000-0000-4000-8000-000000000003', '00000000-0000-4000-8000-0000000000a3', 'active', now() - interval '10 days');

-- ---------------------------------------------------------------------------
-- Helpers. A phone and its line are named by one number, 1 to 3.
-- ---------------------------------------------------------------------------

-- A time as the phone sends it.
create function pg_temp.iso(p_time timestamptz) returns text
language sql as $$
  select to_char(p_time at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"');
$$;

-- An unknown-message item, with some of its values changed.
create function pg_temp.message(p_skeleton text, p_changes jsonb default '{}') returns jsonb
language sql as $$
  select jsonb_build_object(
    'kind', 'unknown',
    'client_item_id', gen_random_uuid(),
    'skeleton', p_skeleton,
    'balance_cents', null,
    'sms_time', pg_temp.iso(now() - interval '2 days'),
    'received_at', pg_temp.iso(now() - interval '1 day')) || p_changes;
$$;

-- Sends items as phone p_line, with the role the API uses. Returns one word
-- per item, in answer order: 'stored,duplicate,rejected:bad_format'.
create function pg_temp.send(p_line int, variadic p_items jsonb[]) returns text
language plpgsql as $$
declare
  v_answer jsonb;
begin
  perform set_config('request.jwt.claims', jsonb_build_object(
    'sub', '00000000-0000-4000-8000-0000000000a' || p_line,
    'role', 'authenticated', 'is_anonymous', true)::text, true);
  set local role authenticated;
  v_answer := public.upload_batch(
    ('20000000-0000-4000-8000-00000000000' || p_line)::uuid, to_jsonb(p_items));
  reset role;
  return (
    select string_agg((a.item ->> 'result') || coalesce(':' || (a.item ->> 'reason'), ''), ','
                      order by a.position)
    from jsonb_array_elements(v_answer) with ordinality as a (item, position));
end;
$$;

-- Stores a message directly, as postgres, with a chosen upload time.
create function pg_temp.store_directly(p_line int, p_skeleton text, p_uploaded_at timestamptz) returns void
language sql as $$
  insert into public.unknown_messages
    (line_id, device_id, client_item_id, skeleton, sms_time, received_at, uploaded_at)
  values
    (('10000000-0000-4000-8000-00000000000' || p_line)::uuid,
     ('20000000-0000-4000-8000-00000000000' || p_line)::uuid,
     gen_random_uuid(), p_skeleton, now() - interval '2 days', now() - interval '1 day', p_uploaded_at);
$$;

create function pg_temp.sha256_hex(p_text text) returns text
language sql as $$ select encode(sha256(convert_to(p_text, 'UTF8')), 'hex'); $$;

-- How many alerts exist for this skeleton's fingerprint.
create function pg_temp.alerts_for(p_skeleton text) returns bigint
language sql as $$
  select count(*) from public.support_alerts
  where fingerprint = internal.skeleton_fingerprint(p_skeleton);
$$;

-- ---------------------------------------------------------------------------
-- The skeleton guard. Everything here is sent by line 1 only.
-- ---------------------------------------------------------------------------

select is(pg_temp.send(1, pg_temp.message(t.skeleton)), 'stored', 'accepted: ' || t.description)
from (values
  ('USD 99.99 Cash-In sent to W W. COMM: USD 9.99. TXN ID:CI999999.9999.T9999999. New balance: USD 999.99',
   'an ordinary skeleton'),
  ($$W .,:;/()+%&'"-? W$$, 'every punctuation mark the masking keeps'),
  ('', 'an empty skeleton, which the masking gives for an empty message'),
  (repeat('9', 500), '500 characters'),
  (repeat('9', 500) || '[cut]', '505 characters, ending in [cut]')
) as t (skeleton, description);

select is(
  pg_temp.send(1, pg_temp.message('W USD ' || digit)), 'rejected:bad_format',
  'refused: the digit ' || digit)
from generate_series(0, 8) as digit;

select is(pg_temp.send(1, pg_temp.message(t.skeleton)), 'rejected:bad_format', 'refused: ' || t.description)
from (values
  ('W' || chr(233),            'an accented letter'),
  (chr(304) || 'D',            'the Turkish capital I with a dot (known limit)'),
  ('USD ' || chr(1641),        'a 9 in Arabic digits'),
  ('W' || chr(10) || 'W',      'a line break inside'),
  ('W' || chr(10),             'a line break at the end'),
  ('W' || chr(9) || 'W',       'a tab'),
  ('W@W',                      'an at sign'),
  ('W|W',                      'a vertical bar'),
  ('W_W',                      'an underscore'),
  ('W [cut] W',                '[cut] before the end'),
  ('W[cut][cut]',              '[cut] twice'),
  ('W [W]',                    'square brackets around anything else'),
  (repeat('9', 501) || '[cut]', '506 characters, ending in [cut]'),
  (repeat('9', 506),           '506 characters')
) as t (skeleton, description);

select is(
  (select count(*) from public.unknown_messages), 5::bigint,
  'only the five accepted skeletons were stored');

-- The table refuses them by itself too, if the function ever has a bug.
select throws_ok(
  $$select pg_temp.store_directly(1, 'W USD 5', now())$$,
  '23514', null,
  'the table itself refuses a real digit');
select throws_ok(
  $$select pg_temp.store_directly(1, repeat('9', 506), now())$$,
  '23514', null,
  'the table itself refuses 506 characters');

-- ---------------------------------------------------------------------------
-- The fingerprint: SHA-256 of the skeleton with variations ironed out
-- ---------------------------------------------------------------------------

select is(
  internal.skeleton_fingerprint(t.skeleton), pg_temp.sha256_hex(t.ironed), t.description)
from (values
  ('USD 99.99 sent to W W', 'USD 9.9 sent to W',
   'runs of digits become one 9, and a two-word name becomes one W'),
  ('USD 9,999.99 sent to W W W', 'USD 9.9 sent to W',
   'a larger amount and a longer name give the same fingerprint'),
  ('USD 9,999,999.99 sent to W', 'USD 9.9 sent to W',
   'so do two thousands commas and a one-word name'),
  ('USD 99.99, paid', 'USD 9.9, paid', 'a comma after a number is kept'),
  ('PAID TO W WAS', 'PAID TO W WAS',
   'a word that only starts with W is not part of the run'),
  ('W W WALLET', 'W WALLET',
   'a run stops before a word that starts with W'),
  ('W-W paid', 'W paid', 'a hyphen joins a run'),
  ($$W'W paid$$, 'W paid', 'an apostrophe joins a run'),
  ('W. W paid', 'W. W paid', 'known limit: a full stop ends a run'),
  ('TXN ID:CI999999.9999.T9999999', 'TXN ID:CI9.9.T9', 'a reference keeps its shape'),
  ('W W[cut]', 'W[cut]', 'a cut skeleton keeps its mark'),
  ('', '', 'an empty skeleton has a fingerprint')
) as t (skeleton, ironed, description);
select isnt(
  internal.skeleton_fingerprint('USD 99.99 sent to W'),
  internal.skeleton_fingerprint('USD 99.99 paid to W'),
  'another wording gives another fingerprint');

-- ---------------------------------------------------------------------------
-- The stored row
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send(1, pg_temp.message('W USD 9,999.99 stored row W W',
    '{"client_item_id": "50000000-0000-4000-8000-000000000001", "balance_cents": 82700}')),
  'stored',
  'an unknown message with a balance is stored');
select results_eq(
  $$select line_id, device_id, skeleton, fingerprint, balance_cents, sms_time, received_at,
           uploaded_at > now() and uploaded_at <= clock_timestamp()
    from public.unknown_messages
    where client_item_id = '50000000-0000-4000-8000-000000000001'$$,
  $$values ('10000000-0000-4000-8000-000000000001'::uuid, '20000000-0000-4000-8000-000000000001'::uuid,
            'W USD 9,999.99 stored row W W'::text, pg_temp.sha256_hex('W USD 9.9 stored row W'),
            82700::bigint,
            date_trunc('milliseconds', now() - interval '2 days'),
            date_trunc('milliseconds', now() - interval '1 day'),
            true)$$,
  'the skeleton is stored as sent, with the ironed-out fingerprint and the real upload time');

-- 428C9: the column is worked out by the database and cannot be written.
select throws_ok(
  $$insert into public.unknown_messages
      (line_id, device_id, client_item_id, skeleton, fingerprint, sms_time, received_at, uploaded_at)
    values ('10000000-0000-4000-8000-000000000001', '20000000-0000-4000-8000-000000000001',
            gen_random_uuid(), 'W', repeat('0', 64), now(), now(), now())$$,
  '428C9', null,
  'nobody can supply a fingerprint of their own, not even postgres');

-- ---------------------------------------------------------------------------
-- A retried upload
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send(1, pg_temp.message('W another text',
    '{"client_item_id": "50000000-0000-4000-8000-000000000001"}')),
  'duplicate',
  'an item id already used on this line is a duplicate, whatever the skeleton');
select results_eq(
  $$select skeleton from public.unknown_messages
    where client_item_id = '50000000-0000-4000-8000-000000000001'$$,
  $$values ('W USD 9,999.99 stored row W W'::text)$$,
  'the first message is still the only one with that id, unchanged');
select is(
  pg_temp.send(2, pg_temp.message('W line two',
    '{"client_item_id": "50000000-0000-4000-8000-000000000001"}')),
  'stored',
  'the same item id on another line is another message');

-- ---------------------------------------------------------------------------
-- The alert: one format on two lines within 24 hours
-- ---------------------------------------------------------------------------

select is(
  (select count(*) from public.support_alerts), 0::bigint,
  'nothing so far raised an alert');

select is(
  pg_temp.send(1, pg_temp.message('USD 99.99 new format W W'),
                  pg_temp.message('USD 99.99 new format W W')),
  'stored,stored',
  'line 1 sends a new format twice');
select is(
  pg_temp.alerts_for('USD 99.99 new format W W'), 0::bigint,
  'twice on one line raises no alert');
select is(
  pg_temp.send(2, pg_temp.message('USD 9,999.99 new format W W W')),
  'stored',
  'line 2 sends the same format with a larger amount and a longer name');
select results_eq(
  $$select kind, line_count::int, created_at > now(),
           first_seen_at = (select min(u.uploaded_at) from public.unknown_messages u
                            where u.fingerprint = a.fingerprint)
    from public.support_alerts a
    where a.fingerprint = internal.skeleton_fingerprint('USD 99.99 new format W W')$$,
  $$values ('unknown_format_spread'::text, 2, true, true)$$,
  'the second line raises exactly one alert');
select is(
  pg_temp.send(3, pg_temp.message('USD 9.99 new format W')),
  'stored',
  'line 3, another owner''s, sends the same format');
select is(
  pg_temp.alerts_for('USD 99.99 new format W W'), 1::bigint,
  'a third line adds no alert');
select is(
  pg_temp.send(2, pg_temp.message('USD 99.99 new format W')),
  'stored',
  'line 2 sends it again');
select is(
  pg_temp.alerts_for('USD 99.99 new format W W'), 1::bigint,
  'and that adds no alert either');

-- The 24 hours are counted from the upload, never from the SMS time. In the
-- next two, all SMS times are the same.
do $$ begin
  perform pg_temp.store_directly(1, 'W uploaded long ago', now() - interval '25 hours');
  perform pg_temp.store_directly(1, 'W uploaded yesterday', now() - interval '23 hours');
end; $$;
select is(pg_temp.send(2, pg_temp.message('W uploaded long ago')), 'stored',
  'line 2 sends a format line 1 uploaded 25 hours ago');
select is(pg_temp.alerts_for('W uploaded long ago'), 0::bigint,
  'more than 24 hours apart raises no alert');
select is(pg_temp.send(2, pg_temp.message('W uploaded yesterday')), 'stored',
  'line 2 sends a format line 1 uploaded 23 hours ago');
select is(pg_temp.alerts_for('W uploaded yesterday'), 1::bigint,
  'less than 24 hours apart raises one');

-- Here the SMS times are 5 days apart, but the uploads are not.
do $$ begin
  perform pg_temp.send(1, pg_temp.message('W sent late', jsonb_build_object(
    'sms_time', pg_temp.iso(now() - interval '6 days'))));
  perform pg_temp.send(2, pg_temp.message('W sent late', jsonb_build_object(
    'sms_time', pg_temp.iso(now() - interval '1 day'))));
end; $$;
select is(pg_temp.alerts_for('W sent late'), 1::bigint,
  'old and new messages uploaded together raise an alert');

-- An earlier alert silences new ones for 24 hours, and no longer.
do $$ begin
  insert into public.support_alerts (kind, fingerprint, line_count, first_seen_at, created_at) values
    ('unknown_format_spread', internal.skeleton_fingerprint('W old alert'), 2,
     now() - interval '26 hours', now() - interval '25 hours'),
    ('unknown_format_spread', internal.skeleton_fingerprint('W recent alert'), 2,
     now() - interval '24 hours', now() - interval '23 hours');
  perform pg_temp.send(1, pg_temp.message('W old alert'), pg_temp.message('W recent alert'));
  perform pg_temp.send(2, pg_temp.message('W old alert'), pg_temp.message('W recent alert'));
end; $$;
select is(pg_temp.alerts_for('W old alert'), 2::bigint,
  'an alert from 25 hours ago does not stop a new one');
select is(pg_temp.alerts_for('W recent alert'), 1::bigint,
  'an alert from 23 hours ago does');

-- Line 1 sent an empty skeleton at the start of this file.
do $$ begin perform pg_temp.send(2, pg_temp.message('')); end; $$;
select is(pg_temp.alerts_for(''), 1::bigint,
  'known limit: all empty messages share one fingerprint, so two lines raise an alert');

-- collate "default" is explained in file 04.
select results_eq(
  $$select string_agg(a.attname::text, ',' order by a.attname::text collate "C")
             collate "default"
    from pg_attribute a
    where a.attrelid = 'public.support_alerts'::regclass and a.attnum > 0 and not a.attisdropped$$,
  $$values ('created_at,fingerprint,first_seen_at,id,kind,line_count'::text)$$,
  'an alert has no column for a line, an owner or a skeleton');

-- ---------------------------------------------------------------------------
-- Balance, and an item with two faults
-- ---------------------------------------------------------------------------

select is(
  pg_temp.send(1, pg_temp.message('W balance', '{"balance_cents": 0}')), 'stored',
  'a balance of 0 is accepted');
select is(
  pg_temp.send(1, pg_temp.message('W balance', '{"balance_cents": 1000000000000}')), 'rejected:bad_format',
  'a balance of 10^12 cents is refused');

-- The phone tries again later after future_time, so that answer must never
-- hide a fault that time will not cure.
select is(
  pg_temp.send(1, pg_temp.message('W USD 5', jsonb_build_object(
    'received_at', pg_temp.iso(clock_timestamp() + interval '1 hour')))),
  'rejected:bad_format',
  'a bad skeleton from the future is bad_format, not future_time');

select * from finish();

rollback;
