# Race checks: two real connections compete, which one pgTAP file cannot show.
#
# Run it from any folder:
#   powershell -ExecutionPolicy Bypass -File C:\dev\fw\backend\supabase\race-checks\run-races.ps1
#
# IT WIPES THE LOCAL DATABASE, before and after, because ledger rows cannot be
# deleted. It only works on the local container supabase_db_floatwatch, needs no
# key or password, and prints none. The result is saved to notes\last-race.txt.
#
# A held race: A makes its call and keeps its transaction open. B makes the
# competing call. A asks Postgres whether B is really waiting for A, and only
# then finishes. Without that wait the case is a FAIL, whatever the answers.
#
# A crossed race: A and B send the same 50 items in opposite order, 40 times,
# each round started at one shared moment. At least 20 rounds must overlap.
#
# All data is invented. Line codes come from the reserved fake range.
# This file is plain ASCII, so that Windows PowerShell and psql both read it.

$ErrorActionPreference = 'Stop'

$container     = 'supabase_db_floatwatch'
$expectedCases = 20
$backend       = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$notes         = Join-Path (Split-Path $backend -Parent) 'notes'
$resultFile    = Join-Path $notes 'last-race.txt'
$lines         = New-Object System.Collections.Generic.List[string]

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

function Save-Result {
  [IO.File]::WriteAllLines($resultFile, $lines, (New-Object Text.UTF8Encoding($false)))
}

# Saved after every line, so an old result can never pass for a new one.
function Add-Line([string]$Text) {
  $lines.Add($Text)
  Save-Result
  Write-Host $Text
}

# ---------------------------------------------------------------------------
# Running programs. SQL goes in through standard input, because Windows
# PowerShell can strip the quotes from an argument. Every wait has a limit, so
# the run always ends.
# ---------------------------------------------------------------------------

# Set when a program could not be stopped. The last reset is then not started,
# because the two could clash.
$leftRunning = $false

# Stops a program and everything it started, such as the reset behind cmd.exe.
function Stop-Program($Process) {
  $hasEnded = $false
  try {
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName        = Join-Path $env:SystemRoot 'System32\taskkill.exe'
    $info.Arguments       = "/PID $($Process.Id) /T /F"
    $info.UseShellExecute = $false
    $info.CreateNoWindow  = $true
    $killer   = [Diagnostics.Process]::Start($info)
    $hasEnded = $killer.WaitForExit(15000) -and $killer.ExitCode -eq 0 -and $Process.WaitForExit(10000)
  } catch { }
  if (-not $hasEnded) { $script:leftRunning = $true }
}

function Start-Program([string]$File, [string]$Arguments, [string]$Text) {
  $info = New-Object Diagnostics.ProcessStartInfo
  $info.FileName               = $File
  $info.Arguments              = $Arguments
  $info.WorkingDirectory       = $backend
  $info.UseShellExecute        = $false
  $info.CreateNoWindow         = $true
  $info.RedirectStandardInput  = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError  = $true
  $process = [Diagnostics.Process]::Start($info)
  $started = @{
    Process = $process
    Out     = $process.StandardOutput.ReadToEndAsync()
    Err     = $process.StandardError.ReadToEndAsync()
    Problem = $null
  }
  try {
    if ($Text) {
      $bytes = [Text.Encoding]::ASCII.GetBytes($Text.Replace("`r", ''))
      $sending = $process.StandardInput.BaseStream.WriteAsync($bytes, 0, $bytes.Length)
      if ([Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($sending), 30000) -lt 0) {
        # The input is left as it is: closing it could block too.
        $started.Problem = 'did not take its input within 30 seconds'
        Stop-Program $process
        return $started
      }
      if ($sending.IsFaulted) { return $started }
      $process.StandardInput.BaseStream.Flush()
    }
    $process.StandardInput.Close()
  } catch [IO.IOException] {
    # The program ended early. Its exit code tells the rest.
  }
  return $started
}

function Wait-Program($Started, [int]$Seconds) {
  $problem = $Started.Problem
  if (-not $problem -and -not $Started.Process.WaitForExit($Seconds * 1000)) {
    $problem = "no end after $Seconds seconds"
    Stop-Program $Started.Process
  }
  # A program can end while something it started still holds its output open.
  # That can no longer be found through the program, so it cannot be stopped.
  if (-not $problem -and
      -not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($Started.Out, $Started.Err), 30000)) {
    $problem = 'ended, but something it started still runs'
    $script:leftRunning = $true
  }
  if ($problem) { return @{ Code = -1; Out = ''; Err = $problem } }
  return @{ Code = $Started.Process.ExitCode; Out = $Started.Out.Result; Err = $Started.Err.Result }
}

function Start-Sql([string]$Sql) {
  Start-Program 'docker' "exec -i $container psql -X -q -A -t -v ON_ERROR_STOP=1 -U postgres -d postgres" $Sql
}

function Invoke-Sql([string]$Sql) {
  Wait-Program (Start-Sql $Sql) 90
}

function Get-FirstLine([string]$Text) {
  return ($Text.Trim() -split "`n")[0].Trim()
}

# A session prints its results as name=value lines.
function Get-Value($Result, [string]$Name) {
  return [regex]::Match($Result.Out, "(?m)^$Name=(.*)$").Groups[1].Value.Trim()
}

# The last three lines a failed program printed, without any that could hold a key.
function Get-Reason($Result) {
  $text = if ($Result.Err.Trim()) { $Result.Err } else { $Result.Out }
  $safe = $text -split "`r?`n" |
    Where-Object { $_.Trim() -and $_ -notmatch 'sb_secret_|sb_publishable_|eyJ|_KEY=|SECRET' } |
    Select-Object -Last 3 | ForEach-Object { $_.Trim() }
  return $safe -join ' / '
}

# The CLI resets the local database unless it is told otherwise.
function Reset-Database {
  # Windows needs cmd.exe to start npx. On GitHub's Linux computers npx starts directly.
  $started = if ($env:OS -eq 'Windows_NT') {
    Start-Program 'cmd.exe' '/d /c npx supabase db reset' ''
  } else {
    Start-Program 'npx' 'supabase db reset' ''
  }
  $reset = Wait-Program $started 600
  if ($reset.Code -ne 0) { throw "db reset failed (exit code $($reset.Code)): $(Get-Reason $reset)" }
  foreach ($attempt in 1..30) {
    if ((Invoke-Sql 'select 1;').Code -eq 0) { return }
    if ($leftRunning) { throw 'a program could not be stopped' }
    Start-Sleep -Seconds 2
  }
  throw 'the database did not answer after the reset'
}

# ---------------------------------------------------------------------------
# Helpers inside the database, in a schema that the last reset removes.
# Every case has a number, c, which gives it its own users, lines and phones.
# ---------------------------------------------------------------------------

$helpers = @'
create schema race;

create table race.codes  (c int, line int, code text not null, primary key (c, line));
create table race.timing (c int, what text, at timestamptz not null, primary key (c, what));
create table race.rounds_log (
  c int, who text, round int, began_at timestamptz, ended_at timestamptz, answer text,
  primary key (c, who, round));

-- Owners are users 1 and 2; phones 1 and 2 are users 11 and 12.
create function race.user_id(c int, n int) returns uuid language sql immutable as $$
  select ('a0000000-0000-4000-8000-' || lpad((c * 100 + n)::text, 12, '0'))::uuid $$;
create function race.line_id(c int, n int) returns uuid language sql immutable as $$
  select ('10000000-0000-4000-8000-' || lpad((c * 100 + n)::text, 12, '0'))::uuid $$;
create function race.device_id(c int, n int) returns uuid language sql immutable as $$
  select ('20000000-0000-4000-8000-' || lpad((c * 100 + n)::text, 12, '0'))::uuid $$;
-- Four codes per case, from 099904 to 099983.
create function race.line_code(c int, n int) returns text language sql immutable as $$
  select lpad((99900 + c * 4 + n)::text, 6, '0') $$;

create function race.paired(c int, n int) returns timestamptz language sql as $$
  select d.paired_at from public.devices d where d.id = race.device_id(c, n) $$;
create function race.ended(c int, n int) returns timestamptz language sql as $$
  select d.ended_at from public.devices d where d.id = race.device_id(c, n) $$;

-- Phone n always uses device n.
create function race.add_device(
  c int, n int, line int, paired_at timestamptz,
  ended_at timestamptz default null, status text default 'active'
) returns void language sql as $$
  insert into public.devices (id, line_id, auth_user_id, status, paired_at, ended_at)
  values (race.device_id(c, n), race.line_id(c, line), race.user_id(c, 10 + n),
          status, paired_at, ended_at) $$;

-- Owner 1 with line 1, owner 2 with line 2, and two phones, not yet paired.
create function race.add_people(c int) returns void language sql as $$
  insert into auth.users (id, aud, role, email, is_anonymous)
  select race.user_id(c, n), 'authenticated', 'authenticated',
         case when n < 10 then 'owner-' || c || '-' || n || '@example.test' end, n > 10
  from unnest(array[1, 2, 11, 12]) n;
  insert into public.owners (id, display_name)
  select race.user_id(c, n), 'Owner ' || n from generate_series(1, 2) n $$;
create function race.setup(c int) returns void language sql as $$
  select race.add_people(c);
  insert into public.lines (id, owner_id, provider, line_code)
  select race.line_id(c, n), race.user_id(c, n), 'ecocash', race.line_code(c, n)
  from generate_series(1, 2) n $$;

-- Line 1 was archived an hour ago and line 2 has its code. Phone 1 ended and
-- phone 2 was paired in the same minute.
create function race.setup_shared_code(c int) returns void language plpgsql as $$
declare
  v_minute timestamptz := date_trunc('minute', clock_timestamp()) - interval '1 hour';
begin
  perform race.add_people(c);
  insert into public.lines (id, owner_id, provider, line_code, archived_at) values
    (race.line_id(c, 1), race.user_id(c, 1), 'ecocash', race.line_code(c, 1), v_minute + interval '10 seconds'),
    (race.line_id(c, 2), race.user_id(c, 2), 'ecocash', race.line_code(c, 1), null);
  perform race.add_device(c, 1, 1, v_minute - interval '10 days', v_minute + interval '10 seconds', 'unpaired');
  perform race.add_device(c, 2, 2, v_minute + interval '40 seconds');
end $$;

-- Items. The figures are always the same.
create function race.iso(p_time timestamptz) returns text language sql as $$
  select to_char(p_time at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
create function race.txn(p_time timestamptz, p_number int) returns jsonb language sql as $$
  select jsonb_build_object(
    'kind', 'transaction', 'client_item_id', gen_random_uuid(),
    'type', 'cash_in_present', 'currency', 'USD',
    'amount_cents', 3000, 'net_sent_cents', null, 'balance_cents', 82700, 'commission_cents', 12,
    'reference', 'CI' || to_char(p_time at time zone 'Africa/Harare', 'YYMMDD.HH24MI')
                 || '.T' || (1000000 + p_number),
    'counterparty', 'customer', 'counterparty_agent_code', null,
    'sms_time', race.iso(p_time), 'received_at', race.iso(p_time)) $$;
create function race.txns(p_time timestamptz, variadic p_numbers int[]) returns jsonb language sql as $$
  select jsonb_agg(race.txn(p_time, n)) from unnest(p_numbers) n $$;
-- The number becomes letters, because all digits give one fingerprint.
create function race.unknown(p_time timestamptz, p_number int) returns jsonb language sql as $$
  select jsonb_build_object(
    'kind', 'unknown', 'client_item_id', gen_random_uuid(),
    'skeleton', 'W USD 99.99 RACE' || translate(p_number::text, '0123456789', 'ABCDEFGHIJ'),
    'balance_cents', null, 'sms_time', race.iso(p_time), 'received_at', race.iso(p_time)) $$;

-- Runs p_sql as a signed-in user, with the role the API uses. An error is
-- returned as text. The locks of a call that worked stay with the caller.
create function race.call(p_user uuid, p_is_phone boolean, p_sql text) returns text
language plpgsql as $$
declare
  v_answer text;
begin
  perform set_config('request.jwt.claims', jsonb_build_object(
    'sub', p_user, 'role', 'authenticated', 'is_anonymous', p_is_phone)::text, true);
  set local role authenticated;
  execute p_sql into v_answer;
  reset role;
  return coalesce(v_answer, 'nothing');
exception when others then
  return 'error: ' || sqlerrm;
end $$;

-- 'stored,rejected:after_end', or the error.
create function race.upload(c int, n int, p_items jsonb) returns text language plpgsql as $$
declare
  v_answer text := race.call(race.user_id(c, 10 + n), true,
    format('select public.upload_batch(%L, %L)::text', race.device_id(c, n), p_items));
begin
  if v_answer like 'error: %' then
    return v_answer;
  end if;
  return (
    select string_agg((a.item ->> 'result') || coalesce(':' || (a.item ->> 'reason'), ''), ',' order by a.n)
    from jsonb_array_elements(v_answer::jsonb) with ordinality as a (item, n));
end $$;

-- Owner n always owns line n.
create function race.make_code(p_c int, p_line int) returns void language sql as $$
  insert into race.codes values (p_c, p_line, race.call(race.user_id(p_c, p_line), false,
    format('select public.create_pairing_code(%L)', race.line_id(p_c, p_line)))) $$;
create function race.claim(p_c int, p_phone int, p_line int) returns text language sql as $$
  select race.call(race.user_id(p_c, 10 + p_phone), true, format(
    'select ''ok'' || left(public.claim_pairing_code(%L, null, null, null)::text, 0)',
    (select k.code from race.codes k where k.c = p_c and k.line = p_line))) $$;
create function race.archive(c int, line int) returns text language sql as $$
  select race.call(race.user_id(c, line), false, format(
    'select ''ok'' || coalesce(public.archive_line(%L)::text, '''')', race.line_id(c, line))) $$;
create function race.unpair(c int, line int, n int) returns text language sql as $$
  select race.call(race.user_id(c, line), false, format(
    'select ''ok'' || coalesce(public.unpair_device(%L)::text, '''')', race.device_id(c, n))) $$;
create function race.correct_code(c int, line int, p_code text) returns text language sql as $$
  select race.call(race.user_id(c, line), false, format(
    'update public.lines set line_code = %L where id = %L returning ''ok''', p_code, race.line_id(c, line))) $$;

-- A calls this inside its open transaction. True once Postgres says that B
-- waits for A. With p_until, A then also holds on until just after that time.
create function race.hold(p_c int, p_until timestamptz default null) returns boolean
language plpgsql as $$
declare
  v_give_up   timestamptz := clock_timestamp() + interval '15 seconds';
  v_is_waited boolean := false;
begin
  perform set_config('application_name', 'race ' || p_c || ' A holds', false);
  while not v_is_waited and clock_timestamp() < v_give_up loop
    perform pg_sleep(0.05);
    perform pg_stat_clear_snapshot();
    select exists (
      select 1 from pg_stat_activity s
      where s.application_name = 'race ' || p_c || ' B'
        and pg_backend_pid() = any (pg_blocking_pids(s.pid))) into v_is_waited;
  end loop;
  if p_until is not null then
    perform pg_sleep_until(p_until + interval '1 second');
  end if;
  return v_is_waited;
end $$;
create function race.wait_for_a(p_c int) returns void language plpgsql as $$
declare
  v_give_up timestamptz := clock_timestamp() + interval '45 seconds';
begin
  while not exists (select 1 from pg_stat_activity s
                    where s.application_name = 'race ' || p_c || ' A holds') loop
    if clock_timestamp() > v_give_up then
      raise exception 'A never held its transaction open';
    end if;
    perform pg_sleep(0.05);
    perform pg_stat_clear_snapshot();
  end loop;
end $$;

-- B cannot see the end time that A has not committed yet, so it uses the
-- current minute. This makes sure the minute does not change in between.
create function race.wait_for_room() returns void language plpgsql as $$
begin
  if extract(second from clock_timestamp()) > 40 then
    perform pg_sleep_until(date_trunc('minute', clock_timestamp()) + interval '60.2 seconds');
  end if;
end $$;

-- Both sessions say they are ready, then agree on one start time.
create function race.meet(p_c int) returns timestamptz language plpgsql as $$
declare
  v_give_up timestamptz := clock_timestamp() + interval '30 seconds';
begin
  while (select count(*) from race.timing t where t.c = p_c and t.what like 'ready%') < 2 loop
    if clock_timestamp() > v_give_up then
      raise exception 'the other session never came';
    end if;
    perform pg_sleep(0.05);
  end loop;
  return (select max(t.at) + interval '1 second' from race.timing t where t.c = p_c and t.what like 'ready%');
end $$;
create procedure race.rounds(p_c int, p_who text, p_kind text) language plpgsql as $$
declare
  v_n     int := case p_who when 'A' then 1 else 2 end;
  v_time  timestamptz := coalesce(race.ended(p_c, v_n), race.paired(p_c, v_n));
  v_start timestamptz := race.meet(p_c);
  v_items  jsonb;
  v_began  timestamptz;
  v_answer text;
begin
  for v_round in 1..40 loop
    select jsonb_agg(
        case p_kind when 'transaction' then race.txn(v_time, v_round * 100 + n)
                    else race.unknown(v_time, v_round * 100 + n) end
        order by case p_who when 'A' then n else -n end)
      into v_items from generate_series(1, 50) n;
    perform pg_sleep_until(v_start + v_round * interval '250 milliseconds');
    v_began := clock_timestamp();
    v_answer := race.upload(p_c, v_n, v_items);
    insert into race.rounds_log values (p_c, p_who, v_round, v_began, clock_timestamp(), v_answer);
    commit;
  end loop;
end $$;
create function race.overlapped(p_c int) returns bigint language sql as $$
  select count(*) from race.rounds_log a join race.rounds_log b using (c, round)
  where c = p_c and a.who = 'A' and b.who = 'B'
    and a.began_at < b.ended_at and b.began_at < a.ended_at $$;

-- What a case left behind. "whole" also means that seq has no gap.
create function race.summary(p_c int) returns text language sql as $$
  select format('line1=%s line2=%s conflicts=%s unknown=%s alerts=%s chains=%s',
    (select count(*) from public.transactions t where t.line_id = race.line_id(p_c, 1)),
    (select count(*) from public.transactions t where t.line_id = race.line_id(p_c, 2)),
    (select count(*) from public.ledger_conflicts k where k.line_id in (race.line_id(p_c, 1), race.line_id(p_c, 2))),
    (select count(*) from public.unknown_messages u where u.line_id in (race.line_id(p_c, 1), race.line_id(p_c, 2))),
    (select count(*) from public.support_alerts s where s.fingerprint in (
      select u.fingerprint from public.unknown_messages u
      where u.line_id in (race.line_id(p_c, 1), race.line_id(p_c, 2)))),
    case when internal.verify_ledger_chain(race.line_id(p_c, 1)) is null
          and internal.verify_ledger_chain(race.line_id(p_c, 2)) is null then 'whole' else 'BROKEN' end) $$;
'@

# ---------------------------------------------------------------------------
# The cases. {c} becomes the case number. Summary is what must be left behind;
# Check is any further condition that must be true.
# ---------------------------------------------------------------------------

$oneRow  = 'line1=1 line2=0 conflicts=0 unknown=0 alerts=0 chains=whole'
$nothing = 'line1=0 line2=0 conflicts=0 unknown=0 alerts=0 chains=whole'

# Phone 1 has been on line 1 for two days.
$pairedLine = "select race.setup({c}); select race.add_device({c}, 1, 1, now() - interval '2 days');"
$oneUpload  = "race.upload({c}, 1, race.txns(race.paired({c}, 1) + interval '1 hour', 1))"
# One item from the minute the phone ended, and one from the minute after it.
$lateUpload = "race.upload({c}, 1, race.txns(clock_timestamp(), 1) || race.txns(clock_timestamp() + interval '1 minute', 2))"
$lateAnswer = 'stored,rejected:after_end'
$lateCheck  = "(select t.reference_time = date_trunc('minute', d.ended_at) and t.uploaded_at > d.ended_at and d.status = '{status}'
  from public.transactions t join public.devices d on d.id = t.device_id where t.line_id = race.line_id({c}, 1))"
# The line and its only phone ended at the same moment.
$archivedTogether = "(select l.archived_at = d.ended_at and d.status = 'unpaired'
  from public.lines l join public.devices d on d.line_id = l.id where l.id = race.line_id({c}, 1))"

$cases = @(
  @{ Name = '1   one phone sends the same reference twice'
     Setup = $pairedLine; A = $oneUpload; B = $oneUpload
     AnswerA = 'stored'; AnswerB = 'duplicate'; Summary = $oneRow },

  @{ Name = '2   the same, but the first upload is rolled back'
     Setup = $pairedLine; A = $oneUpload; B = $oneUpload; End = 'rollback'
     AnswerA = 'stored'; AnswerB = 'stored'; Summary = $oneRow },

  @{ Name = '3   one phone sends two different batches'
     Setup = $pairedLine
     A = "race.upload({c}, 1, race.txns(race.paired({c}, 1) + interval '1 hour', 1, 2, 3))"
     B = "race.upload({c}, 1, race.txns(race.paired({c}, 1) + interval '1 hour', 4, 5, 6))"
     AnswerA = 'stored,stored,stored'; AnswerB = 'stored,stored,stored'
     Summary = 'line1=6 line2=0 conflicts=0 unknown=0 alerts=0 chains=whole' },

  @{ Name = '4a  archived line, then the new line with its code'
     Setup = 'select race.setup_shared_code({c});'
     A = 'race.upload({c}, 1, race.txns(race.ended({c}, 1), 1))'
     B = 'race.upload({c}, 2, race.txns(race.paired({c}, 2), 1))'
     AnswerA = 'stored'; AnswerB = 'conflict'
     Summary = 'line1=1 line2=0 conflicts=1 unknown=0 alerts=0 chains=whole'
     Check = "(select k.differing_fields = '{line_id}' from public.ledger_conflicts k where k.line_id = race.line_id({c}, 2))" },

  @{ Name = '4b  new line, then the archived line with its code'
     Setup = 'select race.setup_shared_code({c});'
     A = 'race.upload({c}, 2, race.txns(race.paired({c}, 2), 1))'
     B = 'race.upload({c}, 1, race.txns(race.ended({c}, 1), 1))'
     AnswerA = 'stored'; AnswerB = 'conflict'
     Summary = 'line1=0 line2=1 conflicts=1 unknown=0 alerts=0 chains=whole'
     Check = "(select k.differing_fields = '{line_id}' from public.ledger_conflicts k where k.line_id = race.line_id({c}, 1))" },

  @{ Name = '5a  upload, then the owner archives the line'
     Setup = $pairedLine; A = $oneUpload; B = 'race.archive({c}, 1)'
     AnswerA = 'stored'; AnswerB = 'ok'; Summary = $oneRow
     Check = "$archivedTogether and (select t.uploaded_at < l.archived_at
       from public.transactions t join public.lines l on l.id = t.line_id where l.id = race.line_id({c}, 1))" },

  @{ Name = '5b  the owner archives the line, then upload'
     Setup = $pairedLine; Before = 'select race.wait_for_room();'
     A = 'race.archive({c}, 1)'; B = $lateUpload
     AnswerA = 'ok'; AnswerB = $lateAnswer; Summary = $oneRow
     Check = $lateCheck.Replace('{status}', 'unpaired') },

  @{ Name = '6a  upload, then a new phone claims the line'
     Setup = "$pairedLine select race.make_code({c}, 1);"
     A = $oneUpload; B = 'race.claim({c}, 2, 1)'
     AnswerA = 'stored'; AnswerB = 'ok'; Summary = $oneRow
     Check = "(select d.status = 'replaced' and t.uploaded_at < d.ended_at
         from public.transactions t join public.devices d on d.id = t.device_id where t.line_id = race.line_id({c}, 1))
       and (select d.auth_user_id = race.user_id({c}, 12)
         from public.devices d where d.line_id = race.line_id({c}, 1) and d.status = 'active')" },

  @{ Name = '6b  a new phone claims the line, then the old one uploads'
     Setup = "$pairedLine select race.make_code({c}, 1);"; Before = 'select race.wait_for_room();'
     A = 'race.claim({c}, 2, 1)'; B = $lateUpload
     AnswerA = 'ok'; AnswerB = $lateAnswer; Summary = $oneRow
     Check = $lateCheck.Replace('{status}', 'replaced') },

  @{ Name = '7   the owner unpairs the phone, then it uploads'
     Setup = $pairedLine; Before = 'select race.wait_for_room();'
     A = 'race.unpair({c}, 1, 1)'; B = $lateUpload
     AnswerA = 'ok'; AnswerB = $lateAnswer; Summary = $oneRow
     Check = $lateCheck.Replace('{status}', 'unpaired') },

  @{ Name = '8   the owner corrects the line code, then upload'
     Setup = $pairedLine
     A = 'race.correct_code({c}, 1, race.line_code({c}, 3))'
     B = "race.upload({c}, 1, race.txns(race.paired({c}, 1) + interval '1 hour', 1, 2))"
     AnswerA = 'ok'; AnswerB = 'stored,stored'
     Summary = 'line1=2 line2=0 conflicts=0 unknown=0 alerts=0 chains=whole'
     Check = '(select bool_and(t.line_code = race.line_code({c}, 3)) from public.transactions t where t.line_id = race.line_id({c}, 1))' },

  @{ Name = '9   replaced phone and new phone, in the minute of the swap'
     Setup = "select race.setup({c});
       select race.add_device({c}, 1, 1, m - interval '2 days', m, 'replaced'), race.add_device({c}, 2, 1, m)
       from (select date_trunc('minute', now()) - interval '1 hour' + interval '30 seconds' as m) x;"
     A = 'race.upload({c}, 1, race.txns(race.ended({c}, 1), 1))'
     B = 'race.upload({c}, 2, race.txns(race.paired({c}, 2), 1))'
     AnswerA = 'stored'; AnswerB = 'duplicate'; Summary = $oneRow },

  @{ Name = '10  one new format from two lines'
     Setup = "$pairedLine select race.add_device({c}, 2, 2, now() - interval '2 days');"
     A = "race.upload({c}, 1, jsonb_build_array(race.unknown(race.paired({c}, 1) + interval '1 hour', 1)))"
     B = "race.upload({c}, 2, jsonb_build_array(race.unknown(race.paired({c}, 2) + interval '1 hour', 1)))"
     AnswerA = 'stored'; AnswerB = 'stored'
     Summary = 'line1=0 line2=0 conflicts=0 unknown=2 alerts=1 chains=whole'
     Check = '(select s.line_count = 2 from public.support_alerts s where s.fingerprint =
       (select min(u.fingerprint) from public.unknown_messages u where u.line_id = race.line_id({c}, 1)))' },

  # The window is set just before A begins, so that it ends while B waits. The
  # check proves that B's call began before the end and finished after it.
  @{ Name = '11  the 7-day window ends while the phone waits'
     Setup = "select race.setup({c});
       select race.add_device({c}, 1, 1, now() - interval '20 days', now() - interval '6 days', 'replaced');
       select race.add_device({c}, 2, 1, now() - interval '6 days');"
     Before = "update public.devices set ended_at = clock_timestamp() - interval '7 days' + interval '8 seconds'
       where id = race.device_id({c}, 1);"
     A = "race.upload({c}, 2, race.txns(race.paired({c}, 2) + interval '1 hour', 1))"
     B = "race.upload({c}, 1, race.txns(race.ended({c}, 1) - interval '1 hour', 2))"
     Until = "race.ended({c}, 1) + interval '7 days'"
     AnswerA = 'stored'; AnswerB = 'error: upload_window_closed'; Summary = $oneRow
     Check = "(select b.at < race.ended({c}, 1) + interval '7 days' and f.at > race.ended({c}, 1) + interval '7 days'
       from race.timing b join race.timing f using (c) where c = {c} and b.what = 'B began' and f.what = 'B finished')" },

  # Without the lock on the line code, these two deadlock.
  @{ Name = '12  crossed references, archived and new line'
     Setup = 'select race.setup_shared_code({c});'; Rounds = 'transaction'
     Check = "(select count(*) = 40 and bool_and(
           least(a.answer, b.answer) = rtrim(repeat('conflict,', 50), ',')
           and greatest(a.answer, b.answer) = rtrim(repeat('stored,', 50), ','))
         from race.rounds_log a join race.rounds_log b using (c, round) where c = {c} and a.who = 'A' and b.who = 'B')
       and (select count(*) = 2000 and count(distinct t.reference) = 2000
         from public.transactions t where t.line_id in (race.line_id({c}, 1), race.line_id({c}, 2)))
       and race.summary({c}) like '% conflicts=2000 unknown=0 alerts=0 chains=whole'" },

  # Without the sorted fingerprint locks, these two deadlock.
  @{ Name = '13  crossed new formats, two lines'
     Setup = "$pairedLine select race.add_device({c}, 2, 2, now() - interval '2 days');"; Rounds = 'unknown'
     Check = "(select count(*) = 80 and bool_and(r.answer = rtrim(repeat('stored,', 50), ',')) from race.rounds_log r where r.c = {c})
       and (select count(distinct u.fingerprint) = 2000 from public.unknown_messages u where u.line_id = race.line_id({c}, 1))
       and race.summary({c}) = 'line1=0 line2=0 conflicts=0 unknown=4000 alerts=2000 chains=whole'" },

  @{ Name = '14  Task 5: two phones claim one code'
     Setup = 'select race.setup({c}); select race.make_code({c}, 1);'
     A = 'race.claim({c}, 1, 1)'; B = 'race.claim({c}, 2, 1)'
     AnswerA = 'ok'; AnswerB = 'error: pairing_code_invalid'; Summary = $nothing
     Check = "(select count(*) = 1 and bool_and(d.status = 'active' and d.auth_user_id = race.user_id({c}, 11))
       from public.devices d where d.line_id = race.line_id({c}, 1))" },

  @{ Name = '15a Task 5: a phone claims, then the owner archives'
     Setup = 'select race.setup({c}); select race.make_code({c}, 1);'
     A = 'race.claim({c}, 1, 1)'; B = 'race.archive({c}, 1)'
     AnswerA = 'ok'; AnswerB = 'ok'; Summary = $nothing
     Check = $archivedTogether },

  @{ Name = '15b Task 5: the owner archives, then a phone claims'
     Setup = 'select race.setup({c}); select race.make_code({c}, 1);'
     A = 'race.archive({c}, 1)'; B = 'race.claim({c}, 1, 1)'
     AnswerA = 'ok'; AnswerB = 'error: pairing_code_invalid'; Summary = $nothing
     Check = '(select l.archived_at is not null from public.lines l where l.id = race.line_id({c}, 1))
       and not exists (select 1 from public.devices d where d.line_id = race.line_id({c}, 1))' },

  @{ Name = '16  Task 5: one phone claims two lines'
     Setup = 'select race.setup({c}); select race.make_code({c}, 1); select race.make_code({c}, 2);'
     A = 'race.claim({c}, 1, 1)'; B = 'race.claim({c}, 1, 2)'
     AnswerA = 'ok'; AnswerB = 'error: already_paired'; Summary = $nothing
     Check = '(select count(*) = 1 and bool_and(d.line_id = race.line_id({c}, 1))
         from public.devices d where d.auth_user_id = race.user_id({c}, 11))
       and (select p.used_at is null and p.cancelled_at is null
         from public.pairing_codes p where p.line_id = race.line_id({c}, 2))' }
)

# ---------------------------------------------------------------------------
# Running one case. Returns the result line, which starts with OK or FAIL.
# ---------------------------------------------------------------------------

function Invoke-Case($Case, [int]$Number) {
  $problems = New-Object System.Collections.Generic.List[string]
  $fill = { param($text) ([string]$text).Replace('{c}', "$Number") }

  $setup = Invoke-Sql (& $fill $Case.Setup)
  if ($setup.Code -ne 0) {
    return "FAIL | $($Case.Name) | setup: $(Get-FirstLine $setup.Err)"
  }

  $start = "set application_name = 'race $Number {who}'; set lock_timeout = '20s'; set statement_timeout = '60s';`n"
  if ($Case.Rounds) {
    $sql = $start + "insert into race.timing values ($Number, 'ready {who}', clock_timestamp());
      call race.rounds($Number, '{who}', '$($Case.Rounds)');"
    $sqlA = $sql.Replace('{who}', 'A')
    $sqlB = $sql.Replace('{who}', 'B')
  } else {
    $until = if ($Case.Until) { & $fill $Case.Until } else { 'null' }
    $end   = if ($Case.End) { $Case.End } else { 'commit' }
    $sqlA = $start.Replace('{who}', 'A') + (& $fill $Case.Before) + "
      begin;
      select 'answer=' || $(& $fill $Case.A);
      select 'waited=' || race.hold($Number, $until)::text;
      $end;"
    $sqlB = $start.Replace('{who}', 'B') + "
      select race.wait_for_a($Number);
      insert into race.timing values ($Number, 'B began', clock_timestamp());
      select 'answer=' || $(& $fill $Case.B);
      insert into race.timing values ($Number, 'B finished', clock_timestamp());"
  }

  $clock = [Diagnostics.Stopwatch]::StartNew()
  $startedA = Start-Sql $sqlA
  $startedB = Start-Sql $sqlB
  $a = Wait-Program $startedA 90
  $b = Wait-Program $startedB ([Math]::Max(1, 90 - [int]$clock.Elapsed.TotalSeconds))
  if ($a.Code -ne 0) { $problems.Add("A stopped: $(Get-FirstLine $a.Err)") }
  if ($b.Code -ne 0) { $problems.Add("B stopped: $(Get-FirstLine $b.Err)") }

  $check = if ($Case.Check) { & $fill $Case.Check } else { 'true' }
  $state = Invoke-Sql "select 'summary=' || race.summary($Number);
    select 'overlapped=' || race.overlapped($Number);
    select 'check=' || coalesce(($check), false)::text;"
  if ($state.Code -ne 0) { $problems.Add("end state: $(Get-FirstLine $state.Err)") }
  $summary = Get-Value $state 'summary'
  if ((Get-Value $state 'check') -ne 'true') { $problems.Add('the end state check is not true') }

  if ($Case.Rounds) {
    $overlapped = Get-Value $state 'overlapped'
    if ([int]('0' + $overlapped) -lt 20) { $problems.Add('fewer than 20 rounds overlapped') }
    $story = "$overlapped of 40 rounds overlapped"
  } else {
    $answerA = Get-Value $a 'answer'
    $answerB = Get-Value $b 'answer'
    $waited  = Get-Value $a 'waited'
    if ($answerA -ne $Case.AnswerA) { $problems.Add("A should be $($Case.AnswerA)") }
    if ($answerB -ne $Case.AnswerB) { $problems.Add("B should be $($Case.AnswerB)") }
    if ($waited -ne 'true')         { $problems.Add('B did not wait for A') }
    if ($summary -ne $Case.Summary) { $problems.Add("should be $($Case.Summary)") }
    $story = "A: $answerA | B waited: $waited | B: $answerB"
  }

  $line = "$($Case.Name) | $story | $summary"
  if ($problems.Count -eq 0) { return "OK   | $line" }
  return "FAIL | $line | PROBLEM: $($problems -join '; ')"
}

# ---------------------------------------------------------------------------
# The run
# ---------------------------------------------------------------------------

[void](New-Item -ItemType Directory -Force $notes)
$okCount    = 0
$mustReset  = $false
$hasStopped = $false  # once true, the verdict can never be PASS
$exitCode   = 1

# With UTF-8 here, .NET can put an invisible mark in front of the SQL.
$oldEncoding = $null
try { $oldEncoding = [Console]::InputEncoding; [Console]::InputEncoding = [Text.Encoding]::ASCII } catch { }

try {
  Add-Line "Race checks, started $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), running"

  if ($env:DOCKER_HOST -and $env:DOCKER_HOST -notmatch '^(npipe|unix)://') {
    throw 'DOCKER_HOST points at another machine'
  }
  $context = Wait-Program (Start-Program 'docker' 'context inspect --format {{.Endpoints.docker.Host}}' '') 30
  if ($context.Code -ne 0 -or $context.Out.Trim() -notmatch '^(npipe|unix)://') {
    throw 'Docker is not the local one'
  }
  $running = Wait-Program (Start-Program 'docker' "inspect --format {{.State.Running}} $container" '') 30
  if ($running.Code -ne 0 -or $running.Out.Trim() -ne 'true') {
    throw "$container is not running"
  }

  Add-Line 'THIS WIPES THE LOCAL DATABASE, before and after. Press Ctrl+C within 5 seconds to stop.'
  Start-Sleep -Seconds 5
  $mustReset = $true
  Reset-Database
  Add-Line 'Local database reset.'

  $installed = Invoke-Sql $helpers
  if ($installed.Code -ne 0) { throw "helpers: $(Get-FirstLine $installed.Err)" }

  $number = 0
  foreach ($case in $cases) {
    $number++
    $line = Invoke-Case $case $number
    if ($line.StartsWith('OK')) { $okCount++ }
    Add-Line $line
  }
} catch {
  $hasStopped = $true  # first, because Add-Line can fail again
  Add-Line "FAIL | the run stopped: $($_.Exception.Message)"
} finally {
  $isClean = $false
  if ($mustReset -and $leftRunning) {
    Add-Line 'FAIL | a program could not be stopped, so the last reset was not started. Wait for it to end, then run npx supabase db reset yourself.'
  } elseif ($mustReset) {
    try {
      Reset-Database
      $isClean = $true
      Add-Line 'Local database reset again.'
    } catch {
      $hasStopped = $true
      Add-Line "FAIL | the last reset: $($_.Exception.Message). Run npx supabase db reset yourself."
    }
  }
  if ($null -ne $oldEncoding) { try { [Console]::InputEncoding = $oldEncoding } catch { } }

  # Against a fixed count, so a case that never ran cannot go unnoticed.
  $verdict = 'FAIL'
  if ($okCount -eq $expectedCases -and $isClean -and -not $hasStopped -and -not $leftRunning) { $verdict = 'PASS'; $exitCode = 0 }
  Add-Line "Result: $verdict, $okCount of $expectedCases OK, finished $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
  Add-Line '--- end of run ---'
  try { $lines | Set-Clipboard } catch { }
}
exit $exitCode
