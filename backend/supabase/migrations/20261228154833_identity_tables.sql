-- Identity and access, 1 of 3: the tables and the helper functions.
--
-- Who is who: an owner is a signed-in user with a row in "owners". A phone is
-- an anonymous user with a row in "devices", bound to one line and through the
-- line to one owner.
--
-- This file gives nobody any access. Row-level security is switched on and
-- every right is taken away, so nothing can be read until:
--   identity_policies   adds the policies, and grants "authenticated" its
--                       rights on the tables, USAGE on the schema "internal"
--                       and EXECUTE on the two helpers below
--   pairing_functions   adds the functions the apps call
--
-- Foreign keys use "on delete restrict": an account, line or phone with
-- history refuses to be deleted, and never takes other rows with it.

-- ---------------------------------------------------------------------------
-- Owners
-- ---------------------------------------------------------------------------

create table public.owners (
  id           uuid        not null,  -- the owner's sign-in
  display_name text        not null,
  created_at   timestamptz not null default now(),

  constraint owners_pkey primary key (id),
  constraint owners_id_fkey
    foreign key (id) references auth.users (id) on delete restrict,
  constraint owners_display_name_not_blank check (btrim(display_name) <> ''),
  constraint owners_display_name_length check (char_length(display_name) <= 100)
);

-- ---------------------------------------------------------------------------
-- Lines
-- ---------------------------------------------------------------------------

create table public.lines (
  id                uuid        not null default gen_random_uuid(),  -- stays the same when line_code is corrected
  owner_id          uuid        not null,
  provider          text        not null,
  line_code         text        not null,  -- text, so a leading zero is kept
  agent_name        text,
  worker_name       text,
  operating_address text,
  -- Zimbabwe local time. Closing earlier than opening means after midnight.
  open_time         time        not null default '07:00',
  close_time        time        not null default '19:00',
  open_days         smallint[]  not null default '{1,2,3,4,5,6}',  -- Monday = 1, Sunday = 7
  created_at        timestamptz not null default now(),
  archived_at       timestamptz,  -- set once, by archive_line; lines are never deleted

  constraint lines_pkey primary key (id),
  constraint lines_owner_id_fkey
    foreign key (owner_id) references public.owners (id) on delete restrict,
  constraint lines_provider_known check (provider in ('ecocash')),
  constraint lines_line_code_format check (line_code ~ '^[0-9]{5,8}$'),
  constraint lines_agent_name_length check (char_length(agent_name) <= 100),
  constraint lines_worker_name_length check (char_length(worker_name) <= 100),
  constraint lines_operating_address_length check (char_length(operating_address) <= 200),
  constraint lines_open_and_close_differ check (open_time <> close_time),
  -- cardinality() is 0 for an empty list, where array_length() would be null
  -- and let it through. A null inside the list is not contained in 1 to 7.
  constraint lines_open_days_valid check (
    cardinality(open_days) > 0
    and open_days <@ '{1,2,3,4,5,6,7}'::smallint[]
  )
);

-- Two live lines cannot share a code. An archived line frees its code.
create unique index lines_one_live_line_per_code
  on public.lines (provider, line_code)
  where archived_at is null;

create index lines_owner_id_idx on public.lines (owner_id);

-- ---------------------------------------------------------------------------
-- Devices: one row per pairing, so a phone that pairs again gets a new row
-- ---------------------------------------------------------------------------

create table public.devices (
  id              uuid        not null default gen_random_uuid(),
  line_id         uuid        not null,
  auth_user_id    uuid        not null,  -- the phone's own anonymous sign-in
  status          text        not null,
  -- No default on purpose. The time must be read from the real clock after the
  -- line is locked; now() would give the time the transaction began.
  paired_at       timestamptz not null,
  ended_at        timestamptz,
  device_model    text,
  android_version text,
  app_version     text,

  constraint devices_pkey primary key (id),
  constraint devices_line_id_fkey
    foreign key (line_id) references public.lines (id) on delete restrict,
  constraint devices_auth_user_id_fkey
    foreign key (auth_user_id) references auth.users (id) on delete restrict,
  constraint devices_status_known check (status in ('active', 'replaced', 'unpaired')),
  constraint devices_ended_at_only_when_ended check (
    (status = 'active') = (ended_at is null)
  ),
  constraint devices_device_model_length check (char_length(device_model) <= 100),
  constraint devices_android_version_length check (char_length(android_version) <= 100),
  constraint devices_app_version_length check (char_length(app_version) <= 100)
);

create unique index devices_one_active_phone_per_line
  on public.devices (line_id)
  where status = 'active';

-- claim_pairing_code looks for this index by name when one phone claims codes
-- for two lines at once. Rename it only together with that function.
create unique index devices_one_active_line_per_phone
  on public.devices (auth_user_id)
  where status = 'active';

-- The two indexes above hold active rows only; these cover ended rows too.
create index devices_line_id_idx on public.devices (line_id);
create index devices_auth_user_id_idx on public.devices (auth_user_id);

-- ---------------------------------------------------------------------------
-- Pairing codes: only the functions in pairing_functions touch this table
-- ---------------------------------------------------------------------------

create table public.pairing_codes (
  id             uuid        not null default gen_random_uuid(),
  line_id        uuid        not null,
  code_hash      text        not null,  -- SHA-256 of the code; the code itself is never stored
  created_by     uuid        not null,
  created_at     timestamptz not null default now(),
  expires_at     timestamptz not null,
  used_at        timestamptz,
  used_by_device uuid,
  cancelled_at   timestamptz,  -- replaced by a newer code, or the line was archived

  constraint pairing_codes_pkey primary key (id),
  constraint pairing_codes_code_hash_key unique (code_hash),
  constraint pairing_codes_line_id_fkey
    foreign key (line_id) references public.lines (id) on delete restrict,
  constraint pairing_codes_created_by_fkey
    foreign key (created_by) references public.owners (id) on delete restrict,
  constraint pairing_codes_used_by_device_fkey
    foreign key (used_by_device) references public.devices (id) on delete restrict,
  constraint pairing_codes_used_together check (
    (used_at is null) = (used_by_device is null)
  ),
  constraint pairing_codes_not_used_and_cancelled check (
    used_at is null or cancelled_at is null
  )
);

-- Open means not used and not cancelled. An expired code still counts as open
-- here, because an index cannot look at the clock; making a new code cancels it.
create unique index pairing_codes_one_open_code_per_line
  on public.pairing_codes (line_id)
  where used_at is null and cancelled_at is null;

-- ---------------------------------------------------------------------------
-- Close the tables. Supabase grants new tables to the API roles by default,
-- and row-level security does not stop TRUNCATE, so every right is revoked.
-- ---------------------------------------------------------------------------

alter table public.owners        enable row level security;
alter table public.lines         enable row level security;
alter table public.devices       enable row level security;
alter table public.pairing_codes enable row level security;

revoke all on table public.owners, public.lines, public.devices, public.pairing_codes
  from public, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Helpers for the policies. The schema "internal" is not in the API's list of
-- schemas (config.jsonc), so the apps cannot call these directly.
--
-- "Security definer" means they run with their creator's rights, so a policy
-- can look into another table without that table's own policies applying. The
-- caller always comes from auth.uid(), never from a parameter, and the empty
-- search_path means every name must be written with its schema.
-- ---------------------------------------------------------------------------

create schema internal;
revoke all on schema internal from public, anon, authenticated, service_role;

-- True when the caller owns this line. Archived lines count too: the owner
-- keeps seeing their phones.
create function internal.owns_line(p_line_id uuid) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.lines l
    where l.id = p_line_id and l.owner_id = auth.uid()
  );
$$;

-- True when the caller has any device row, active or ended.
create function internal.has_device() returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.devices d
    where d.auth_user_id = auth.uid()
  );
$$;

revoke all on function internal.owns_line(uuid), internal.has_device()
  from public, anon, authenticated, service_role;
