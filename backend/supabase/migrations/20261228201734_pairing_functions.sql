-- Identity and access, 3 of 3: the functions the apps call.
--
--   create_pairing_code   an owner gets a one-time code for a line
--   claim_pairing_code    a phone uses the code and becomes the line's phone
--   unpair_device         an owner ends a phone's access
--   archive_line          an owner archives a line, which also ends its phone
--   get_device_line       a phone reads the few columns it needs of its line
--
-- They are "security definer": they run with their creator's rights and pass
-- over the policies, so each one checks its caller itself.
--
-- Rules they all follow:
--   Lock the line first. Every function that changes something takes the lock
--   on the lines row before it judges or changes anything. Two calls for one
--   line therefore take turns, and none can deadlock by locking in another
--   order. "for no key update" makes them wait for each other without blocking
--   rows that only point at the line.
--   Read the clock after the lock, with clock_timestamp(). now() is the time
--   the transaction began, which is too early after a wait.
--   Say little in errors. "Not yours" and "does not exist" are one error, and
--   so are all codes that do not work. No error has a DETAIL or HINT.

-- ---------------------------------------------------------------------------
-- create_pairing_code: returns the plain code once. Only its hash is stored.
-- ---------------------------------------------------------------------------

create function public.create_pairing_code(p_line_id uuid) returns text
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_caller      uuid := auth.uid();
  v_archived_at timestamptz;
  v_now         timestamptz;
  v_code        text;
begin
  if v_caller is null then
    raise exception 'not_allowed';
  end if;

  -- Lock the line first, as every function here does. The owner is part of
  -- the query, so nobody can lock another owner's line.
  select l.archived_at into v_archived_at
  from public.lines l
  where l.id = p_line_id and l.owner_id = v_caller
  for no key update;
  if not found then
    raise exception 'line_not_found';
  end if;
  if v_archived_at is not null then
    raise exception 'line_archived';
  end if;

  v_now := clock_timestamp();
  update public.pairing_codes c set cancelled_at = v_now
  where c.line_id = p_line_id and c.used_at is null and c.cancelled_at is null;

  -- 16 bytes (128 bits) from the cryptographic random generator.
  v_code := encode(extensions.gen_random_bytes(16), 'hex');

  insert into public.pairing_codes (line_id, code_hash, created_by, created_at, expires_at)
  values (p_line_id, encode(sha256(convert_to(v_code, 'UTF8')), 'hex'),
          v_caller, v_now, v_now + interval '10 minutes');
  return v_code;
end;
$$;

-- ---------------------------------------------------------------------------
-- claim_pairing_code: returns the new device id. The line's current phone, if
-- any, is replaced at the exact time the new one is paired.
-- ---------------------------------------------------------------------------

create function public.claim_pairing_code(
  p_code text, p_device_model text, p_android_version text, p_app_version text
) returns uuid
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_caller      uuid := auth.uid();
  v_hash        text := encode(sha256(convert_to(p_code, 'UTF8')), 'hex');
  v_line_id     uuid;
  v_archived_at timestamptz;
  v_code        public.pairing_codes%rowtype;
  v_now         timestamptz;
  v_device_id   uuid;
  v_constraint  text;
begin
  -- The claim must be exactly true: false and missing are both refused.
  if v_caller is null
     or (auth.jwt() ->> 'is_anonymous')::boolean is not true
     or exists (select 1 from public.owners o where o.id = v_caller) then
    raise exception 'not_allowed';
  end if;

  -- Only finds which line to lock. The code is judged after the lock.
  select c.line_id into v_line_id
  from public.pairing_codes c where c.code_hash = v_hash;
  if not found then
    raise exception 'pairing_code_invalid';
  end if;

  select l.archived_at into v_archived_at
  from public.lines l where l.id = v_line_id
  for no key update;

  -- Before "code used", so a repeated claim learns it is already paired.
  if exists (select 1 from public.devices d
             where d.auth_user_id = v_caller and d.status = 'active') then
    raise exception 'already_paired';
  end if;

  select c.* into v_code
  from public.pairing_codes c where c.code_hash = v_hash
  for no key update;

  v_now := clock_timestamp();
  if v_archived_at is not null
     or v_code.used_at is not null
     or v_code.cancelled_at is not null
     or v_code.expires_at <= v_now then
    raise exception 'pairing_code_invalid';
  end if;

  update public.devices d set status = 'replaced', ended_at = v_now
  where d.line_id = v_line_id and d.status = 'active';

  -- Long phone details are cut, so an odd model name cannot stop a pairing.
  begin
    insert into public.devices (line_id, auth_user_id, status, paired_at,
                                device_model, android_version, app_version)
    values (v_line_id, v_caller, 'active', v_now,
            left(p_device_model, 100), left(p_android_version, 100), left(p_app_version, 100))
    returning id into v_device_id;
  exception when unique_violation then
    -- The same phone claimed another line's code at the same moment. The error
    -- undoes this whole claim, so this line keeps its phone and its code.
    get stacked diagnostics v_constraint = constraint_name;
    if v_constraint = 'devices_one_active_line_per_phone' then
      raise exception 'already_paired';
    end if;
    raise;
  end;

  update public.pairing_codes c set used_at = v_now, used_by_device = v_device_id
  where c.id = v_code.id;
  return v_device_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- unpair_device: safe to repeat
-- ---------------------------------------------------------------------------

create function public.unpair_device(p_device_id uuid) returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_caller  uuid := auth.uid();
  v_line_id uuid;
begin
  if v_caller is null then
    raise exception 'not_allowed';
  end if;

  select d.line_id into v_line_id
  from public.devices d join public.lines l on l.id = d.line_id
  where d.id = p_device_id and l.owner_id = v_caller;
  if not found then
    raise exception 'device_not_found';
  end if;

  perform 1 from public.lines l where l.id = v_line_id for no key update;

  -- Active only, so a phone that has already ended keeps its first end time.
  update public.devices d set status = 'unpaired', ended_at = clock_timestamp()
  where d.id = p_device_id and d.status = 'active';
end;
$$;

-- ---------------------------------------------------------------------------
-- archive_line: safe to repeat. Nothing undoes it.
-- ---------------------------------------------------------------------------

create function public.archive_line(p_line_id uuid) returns void
language plpgsql volatile security definer set search_path = ''
as $$
declare
  v_caller      uuid := auth.uid();
  v_archived_at timestamptz;
  v_now         timestamptz;
begin
  if v_caller is null then
    raise exception 'not_allowed';
  end if;

  select l.archived_at into v_archived_at
  from public.lines l
  where l.id = p_line_id and l.owner_id = v_caller
  for no key update;
  if not found then
    raise exception 'line_not_found';
  end if;
  if v_archived_at is not null then
    return;
  end if;

  -- One time for all three, so the phone ends exactly when the line does.
  v_now := clock_timestamp();
  update public.lines l set archived_at = v_now where l.id = p_line_id;
  update public.devices d set status = 'unpaired', ended_at = v_now
  where d.line_id = p_line_id and d.status = 'active';
  update public.pairing_codes c set cancelled_at = v_now
  where c.line_id = p_line_id and c.used_at is null and c.cancelled_at is null;
end;
$$;

-- ---------------------------------------------------------------------------
-- get_device_line: no row unless the caller is an active phone
-- ---------------------------------------------------------------------------

create function public.get_device_line()
returns table (id uuid, provider text, open_time time, close_time time, open_days smallint[])
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_caller uuid := auth.uid();
begin
  if v_caller is null then
    raise exception 'not_allowed';
  end if;

  return query
    select l.id, l.provider, l.open_time, l.close_time, l.open_days
    from public.devices d join public.lines l on l.id = d.line_id
    where d.auth_user_id = v_caller and d.status = 'active';
end;
$$;

-- ---------------------------------------------------------------------------
-- Who may call them. Supabase lets every API role run a new function by
-- default, so all of them are revoked first.
-- ---------------------------------------------------------------------------

revoke all on function
  public.create_pairing_code(uuid), public.claim_pairing_code(text, text, text, text),
  public.unpair_device(uuid), public.archive_line(uuid), public.get_device_line()
  from public, anon, authenticated, service_role;
grant execute on function
  public.create_pairing_code(uuid), public.claim_pairing_code(text, text, text, text),
  public.unpair_device(uuid), public.archive_line(uuid), public.get_device_line()
  to authenticated;
