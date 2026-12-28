-- Identity and access, 2 of 3: who can read and change which rows.
--
-- Two locks work together, and a request must pass both:
--   a grant    says which tables and columns a role may use at all
--   a policy   says which rows of that table the caller may reach
--
-- "using" chooses the existing rows a caller can see or change. "with check"
-- says what a new or changed row may look like.
--
-- (select auth.uid()) instead of plain auth.uid() lets Postgres work out the
-- caller once per query, not once per row.
--
-- pairing_codes has no policy and no grant on purpose: only the functions in
-- pairing_functions reach it. No table has a delete policy or a delete grant.

-- ---------------------------------------------------------------------------
-- Owners: their own row only
-- ---------------------------------------------------------------------------

create policy owners_select_own on public.owners
  for select to authenticated
  using (id = (select auth.uid()));

-- The is_anonymous claim must be exactly false. A token without the claim
-- gives null, "null is false" is false, and the row is refused. A user who has
-- a device row, active or ended, is refused too. One gap is accepted: if the
-- same account claims a code at the same instant, neither side sees the
-- other's unsaved row, and both succeed. It still sees only its own data (see
-- the known limits in docs/system-map.md, section 7).
create policy owners_insert_own on public.owners
  for insert to authenticated
  with check (
    id = (select auth.uid())
    and ((select auth.jwt()) ->> 'is_anonymous')::boolean is false
    and not (select internal.has_device())
  );

create policy owners_update_own on public.owners
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- ---------------------------------------------------------------------------
-- Lines: the owner's own lines. A phone has no policy here: policies choose
-- rows, not columns, so a phone gets its few columns from get_device_line().
-- ---------------------------------------------------------------------------

-- Archived lines included, so the owner keeps their history.
create policy lines_select_own on public.lines
  for select to authenticated
  using (owner_id = (select auth.uid()));

-- The foreign key to owners refuses a caller who has no owners row.
create policy lines_insert_own on public.lines
  for insert to authenticated
  with check (owner_id = (select auth.uid()));

-- Live lines only: an archived line is read-only. An update of one finds no
-- row, which is not an error.
create policy lines_update_own_live on public.lines
  for update to authenticated
  using (owner_id = (select auth.uid()) and archived_at is null)
  with check (owner_id = (select auth.uid()) and archived_at is null);

-- ---------------------------------------------------------------------------
-- Devices: a phone reads its own rows, active or ended, so it can learn that
-- it has ended. An owner reads the phones of their lines.
-- ---------------------------------------------------------------------------

create policy devices_select_own_or_owner on public.devices
  for select to authenticated
  using (auth_user_id = (select auth.uid()) or internal.owns_line(line_id));

-- ---------------------------------------------------------------------------
-- Grants. The columns left out are the ones nobody may write directly: id
-- (except an owner's own), created_at, archived_at, and after a line is added
-- also owner_id and provider.
-- ---------------------------------------------------------------------------

-- A policy runs its helpers with the caller's rights to call them.
grant usage on schema internal to authenticated;
grant execute on function internal.owns_line(uuid), internal.has_device() to authenticated;

grant select on table public.owners, public.lines, public.devices to authenticated;

grant insert (id, display_name), update (display_name)
  on table public.owners to authenticated;

grant insert (owner_id, provider, line_code, agent_name, worker_name,
              operating_address, open_time, close_time, open_days),
      update (line_code, agent_name, worker_name, operating_address,
              open_time, close_time, open_days)
  on table public.lines to authenticated;
