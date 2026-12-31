# Makes a pairing code for a test phone, until the Owner app can do it.
#
#   powershell -ExecutionPolicy Bypass -File C:\dev\fw\backend\supabase\dev\create-test-pairing.ps1
#   ... -Unpair     unpairs the phone on the test line instead
#
# It plays an invented owner with one invented line (code 099999, from the
# reserved fake range), and creates both when they are missing. The code is made
# by the real create_pairing_code, called as that owner: it is valid for 10
# minutes and cancels the code before it.
#
# It only works on the container supabase_db_floatwatch in this computer's own
# Docker. It needs no key or password and prints none, deletes nothing, and
# saves nothing to a file. Do not save its output either: the pairing code is a
# secret until it is used.
#
# This file is plain ASCII, so that Windows PowerShell and psql both read it.

[CmdletBinding()]
param([switch]$Unpair)

$ErrorActionPreference = 'Stop'

$container = 'supabase_db_floatwatch'
$ownerId   = 'd0000000-0000-4000-8000-000000000001'
$lineId    = 'd0000000-0000-4000-8000-000000000002'

# Runs docker with a time limit. The SQL goes in through standard input, because
# Windows PowerShell can strip the quotes from an argument.
function Invoke-Docker([string]$Arguments, [string]$Text) {
  $info = New-Object Diagnostics.ProcessStartInfo
  $info.FileName               = 'docker'
  $info.Arguments              = $Arguments
  $info.UseShellExecute        = $false
  $info.CreateNoWindow         = $true
  $info.RedirectStandardInput  = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError  = $true
  try { $process = [Diagnostics.Process]::Start($info) }
  catch { throw 'docker could not be started. Is Docker Desktop installed?' }

  $out = $process.StandardOutput.ReadToEndAsync()
  $err = $process.StandardError.ReadToEndAsync()
  try {
    if ($Text) {
      $bytes = [Text.Encoding]::ASCII.GetBytes($Text.Replace("`r", ''))
      $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
      $process.StandardInput.BaseStream.Flush()
    }
    $process.StandardInput.Close()
  } catch [IO.IOException] {
    # The program ended early. Its exit code tells the rest.
  }

  if (-not $process.WaitForExit(30000)) {
    try { $process.Kill() } catch { }
    throw 'docker gave no answer within 30 seconds.'
  }
  if (-not [Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($out, $err), 10000)) {
    throw 'docker ended, but its output did not.'
  }
  return @{ Code = $process.ExitCode; Out = $out.Result; Err = $err.Result }
}

function Invoke-Sql([string]$Sql) {
  $result = Invoke-Docker "exec -i $container psql -X -q -A -t -v ON_ERROR_STOP=1 -U postgres -d postgres" $Sql
  if ($result.Code -ne 0) {
    # Only the error line: what follows it can repeat the statement.
    $reason = [regex]::Match($result.Err, 'ERROR:[^\r\n]*').Value
    if (-not $reason) { $reason = "exit code $($result.Code)" }
    throw "The database refused. $reason"
  }
  return $result.Out
}

# From here to the end of the transaction, the database sees the test owner, as
# it would see the Owner app.
$asOwner = @"
set local request.jwt.claims = '{"sub":"$ownerId","role":"authenticated","is_anonymous":false}';
set local role authenticated;
"@

$unpairSql = @"
begin;
$asOwner
select 'device=' || left(d.id::text, 8)
from public.devices d where d.line_id = '$lineId' and d.status = 'active';
select public.unpair_device(d.id)
from public.devices d where d.line_id = '$lineId' and d.status = 'active';
commit;
"@

$createSql = @"
begin;
insert into auth.users (id, aud, role, email, is_anonymous)
values ('$ownerId', 'authenticated', 'authenticated', 'dev-owner@example.test', false)
on conflict (id) do nothing;
insert into public.owners (id, display_name)
values ('$ownerId', 'Test Owner')
on conflict (id) do nothing;
insert into public.lines (id, owner_id, provider, line_code, agent_name)
values ('$lineId', '$ownerId', 'ecocash', '099999', 'Test Line')
on conflict (id) do nothing;
$asOwner
select 'code=' || public.create_pairing_code('$lineId');
reset role;
select 'expires=' || to_char(c.expires_at at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')
from public.pairing_codes c
where c.line_id = '$lineId' and c.used_at is null and c.cancelled_at is null;
commit;
"@

$exitCode = 1

# With UTF-8 here, .NET can put an invisible mark in front of the SQL.
$oldEncoding = $null
try { $oldEncoding = [Console]::InputEncoding; [Console]::InputEncoding = [Text.Encoding]::ASCII } catch { }

try {
  # The container's name alone does not show that it is on this computer.
  if ($env:DOCKER_HOST -and $env:DOCKER_HOST -notmatch '^(npipe|unix)://') {
    throw 'DOCKER_HOST points at another machine'
  }
  $context = Invoke-Docker 'context inspect --format {{.Endpoints.docker.Host}}' ''
  if ($context.Code -ne 0 -or $context.Out.Trim() -notmatch '^(npipe|unix)://') {
    throw 'Docker is not the local one'
  }
  $state = Invoke-Docker "inspect -f {{.State.Running}} $container" ''
  if ($state.Code -ne 0 -or $state.Out.Trim() -ne 'true') {
    throw "The local database ($container) is not running. Start the local Supabase stack first."
  }

  if ($Unpair) {
    $device = [regex]::Match((Invoke-Sql $unpairSql), '(?m)^device=([0-9a-f]{8})\s*$').Groups[1].Value
    if ($device) { Write-Host "Unpaired device $device." }
    else { Write-Host 'There is no paired phone on the test line.' }
  } else {
    $answer  = Invoke-Sql $createSql
    $code    = [regex]::Match($answer, '(?m)^code=([0-9a-f]{32})\s*$').Groups[1].Value
    $expires = [regex]::Match($answer, '(?m)^expires=(\S+)\s*$').Groups[1].Value
    if (-not $code -or -not $expires) { throw 'The database gave no pairing code.' }

    $until = [DateTimeOffset]::Parse($expires, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime
    Write-Host "Pairing code: $code"
    Write-Host "Valid until:  $($until.ToString('HH:mm:ss')) (10 minutes)"
  }
  $exitCode = 0
} catch {
  Write-Host "FAILED: $($_.Exception.Message)"
} finally {
  if ($null -ne $oldEncoding) { try { [Console]::InputEncoding = $oldEncoding } catch { } }
}
exit $exitCode
