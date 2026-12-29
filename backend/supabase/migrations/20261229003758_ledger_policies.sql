-- The transaction ledger, 2 of 3: owners read the rows of their own lines.
--
-- That is all this file allows. Nobody may add, change or delete a row: only
-- upload_batch() writes here. A phone passes the grants below, because phones
-- and owners share one database role, but it owns no line, so the policies show
-- it no row. support_alerts gets neither a policy nor a grant.
--
-- The policies list the caller's lines once per query. The helper
-- internal.owns_line(), used for devices, runs once per row, which is too slow
-- for tables that only ever grow. The policy on "lines" applies inside the
-- list too, and it shows an owner their archived lines, so the history of an
-- archived line stays readable.

create policy transactions_select_own on public.transactions
  for select to authenticated
  using (line_id in (
    select l.id from public.lines l where l.owner_id = (select auth.uid())));

create policy unknown_messages_select_own on public.unknown_messages
  for select to authenticated
  using (line_id in (
    select l.id from public.lines l where l.owner_id = (select auth.uid())));

create policy ledger_conflicts_select_own on public.ledger_conflicts
  for select to authenticated
  using (line_id in (
    select l.id from public.lines l where l.owner_id = (select auth.uid())));

grant select on table public.transactions, public.unknown_messages to authenticated;

-- Without existing_transaction_id. When a line's code has moved to another
-- owner, that id can be a row of the earlier owner's. Because one column is
-- held back, "select *" on this table is refused: name the columns.
grant select (id, line_id, device_id, reference, differing_fields, detected_at)
  on table public.ledger_conflicts to authenticated;
