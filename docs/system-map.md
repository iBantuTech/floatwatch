# FloatWatch system map

A plain-English map of the system: what each part is, where it lives and how
data moves through it. Keep it current: update it in any task that changes
the structure.

Last updated: Task 7.5 (automatic checks), January 2027.

---

## 1. What FloatWatch is

FloatWatch tracks EcoCash agent lines in Zimbabwe for line owners who don't
run the counter themselves. An app on the line's phone reads EcoCash SMS
messages. An app for the owner shows float, calculated cash, alerts and
reconciliation.

---

## 2. Folder map

```
C:\dev\fw
├── .github/workflows/               the automatic checks GitHub runs (see section 10)
├── .coderabbit.yaml                 when CodeRabbit reviews a pull request (see section 10)
├── mobile/                          Flutter pub workspace (root pubspec lists the three members)
│   ├── agent_app/                   Agent app: runs on the line's company phone (Android only)
│   │   ├── config/                  which server the app is built for; only the example file is committed (see section 6)
│   │   ├── lib/                     Dart: the app start, the capture entry point and the debug screen (see section 6)
│   │   │   └── pairing/             pairing and sign-in: the screen, the steps, the server and the phone's side (see section 6)
│   │   ├── test/                    Dart: tests of the pairing, the start of the app and the debug screen
│   │   └── android/app/src/
│   │       ├── main/kotlin/…/agent/ Kotlin: SMS receiver, capture job, inbox reader, pairing state, saved state, deleted-message check (see section 6)
│   │       ├── debug/               debug builds only: allows unencrypted HTTP to the phone itself
│   │       └── test/kotlin/…/agent/ Kotlin unit tests, run on the computer (the pairing state, the arrival matcher and ledger)
│   ├── owner_app/                   Owner app: for line owners (Android and iOS)
│   └── packages/core/               floatwatch_core: shared code used by both apps
│       ├── lib/
│       │   ├── floatwatch_core.dart what the apps import: coreVersion(), the parser, maskSkeleton() and processInboxBatch()
│       │   └── src/
│       │       ├── capture/         turns a batch of inbox messages into counts (see section 6)
│       │       ├── masking/         masked skeletons (see section 5)
│       │       └── parsing/         the SMS parser (see section 4)
│       │           └── ecocash/     the EcoCash provider
│       └── test/
│           ├── capture/             batch processing tests
│           ├── fixtures/            EcoCash test samples (see section 9)
│           ├── masking/             masking tests
│           ├── parsing/             parser tests
│           ├── support/             test helpers (fixture loader, safe labels)
│           └── *_test.dart          checks on the fixtures, and the version test
├── backend/supabase/                Supabase project (see sections 7 and 8)
│   ├── config.jsonc                 settings of the local stack
│   ├── dev/                         a script that makes a pairing code for a test phone (see section 7)
│   ├── migrations/                  dated SQL files that build the database, run in order
│   ├── race-checks/                 a script that makes two connections compete (see section 8)
│   └── tests/                       pgTAP tests, run inside Postgres
├── docs/                            plain-English docs, including this map
└── notes/                           owner's notes (git-ignored)
```

---

## 3. The parts

| Part | What it is | Today | Later |
| --- | --- | --- | --- |
| `agent_app` | Flutter + Kotlin app, id `tech.ibantu.floatwatch.agent`, Android only | signs in anonymously and pairs with a line through a typed code (Task 7); while paired, wakes on an EcoCash SMS and on app start, reads new EcoCash messages from the phone's inbox, parses them and keeps counts only, shown on a debug screen (Task 4); flags an EcoCash message deleted before it was read (Task 4.5) | stores the parsed numbers and skeletons, queues them for upload (Task 8), QR codes, real consent screen |
| `owner_app` | Flutter app, id `tech.ibantu.floatwatch.owner`, Android and iOS | starter app showing the core version | each line's float, calculated cash, alerts, red flags, reconciliation, reports |
| `floatwatch_core` | Shared package for both apps: parser, models, masking | inbox batch processing (Task 4); masking function (Task 3); EcoCash parser and its result model (Task 2); test fixtures and their checks (Task 1) | — |
| `backend/supabase` | Supabase: Postgres, auth, row-level security, Edge Functions, scheduled jobs | local stack only (CLI 3.6.0, ports 544xx): owners, lines, phones and pairing codes, with row-level security (Task 5); the transaction ledger and the upload function (Task 6) | float and calculated cash (Phase 3); push alerts through Firebase Cloud Messaging (Phase 3) |

`floatwatch_core` is a Flutter package for now (tests run with
`flutter test`). Parser and masking code in its `lib/` must have no Flutter
imports, so it can become pure Dart later without changes.

---

## 4. The SMS parser

Turns one SMS (a sender and a text) into numbers. All under
`mobile/packages/core/lib/src/parsing/`:

| File | What it holds |
| --- | --- |
| `sms_provider.dart` | The contract every SMS provider follows. Only EcoCash is built |
| `ecocash/ecocash_parser.dart` | The EcoCash provider: one exact wording per message type |
| `sms_type.dart` | The seven known message types plus `unknown`, and the kinds of counterparty |
| `parsed_sms.dart` | The result: type, money in cents, reference, reference time, counterparty |
| `sms_parse_result.dart` | The two possible answers: ignored, or parsed |
| `money_text.dart` | Turns `1,040.00` into `104000`. Internal, not exported to the apps |

How a message goes through:

1. **Sender.** Anything not from `+263164USD` is ignored, and nothing about it is kept.
2. **Whitespace.** Every run of spaces, tabs and line breaks becomes one space.
3. **Wording.** The whole message must match one of the seven known wordings.
4. **Reference.** Its prefix must agree with the wording, and its date and time must be real. The time is read as Zimbabwe time (UTC+2) and stored in UTC.
5. **Result.** The money, reference, time and counterparty kind are returned.

A message that fails step 3 or 4 is `unknown`. Every field is then null except
the provider and, when the message shows one, the new USD balance. Only a
figure labelled `New balance` or `New wallet balance` (any case) is kept. The
parser checks only the label, so the figure could still belong to another
wallet. If two such figures differ, neither is kept. An unknown message's
balance is unverified: never take it as the current float without checking it.

**Kept:** the numbers, the reference and, for agent transfers, the other
agent's 6-digit code. **Never kept:** the message text, names and customer
numbers. The result has no field for them.

The parser never throws. Its result contains amounts, so it must never be
written to logs, alerts or error reports.

---

## 5. Masked skeletons

When the parser cannot recognise a message, we still need to see its wording
to find out what it is. `maskSkeleton` turns a message into a skeleton that
shows the wording without the private parts. All under
`mobile/packages/core/lib/src/masking/`:

| File | What it holds |
| --- | --- |
| `sms_skeleton.dart` | `maskSkeleton(text)`, the one function the apps can use |
| `skeleton_allowlist.dart` | The approved words a skeleton may keep. Internal, not exported to the apps |

An invented example:

```
before: USD 30.00 Cash-In sent to TAFADZWA MOYO. COMM: USD 0.12. TXN ID:CI261118.1849.T1000001. New balance: USD 827.00
after:  USD 99.99 Cash-In sent to W W. COMM: USD 9.99. TXN ID:CI999999.9999.T9999999. New balance: USD 999.99
```

- **Words:** approved words stay as written. Every other word becomes `W`.
- **Digits:** every digit becomes `9`.
- **References:** the two prefix letters stay, because they show the kind of
  transaction.
- **Other characters:** whitespace becomes single spaces, common punctuation
  stays, and anything else becomes `?`.
- **Length:** over 500 characters, the skeleton is cut and ends in `[cut]`.

The function is separate from the parser, whose result still holds no message
text. A skeleton may be seen by iBantu support and by the line's owner.

**Before adding an approved word,** check that it is not also a person's name.
A test blocks a list of common names, but it cannot know them all. Known
limit: a name spelled exactly like an approved word, such as `Cash`, would
stay in a skeleton.

---

## 6. SMS capture (Agent app)

Turns every new EcoCash message in the phone's inbox into parsed results,
once each, even when the app is closed. Capture and catch-up are the same
code path. It works only while the phone is paired (see "Pairing on the phone"
below). Before that, and after the pairing has ended, no sender or text is read
from the inbox: the pairing reads only the ids and times of EcoCash messages, and
the debug screen counts them.

How a message goes through:

1. **Wake-up.** When an SMS arrives, Android wakes the receiver. It looks only
   at the sender. If the sender is `+263164USD` (or the debug test sender) and
   the phone is paired, it queues the capture job; otherwise it does nothing
   and logs nothing. Opening the app also queues the job, to catch up on
   anything missed.
2. **Job.** WorkManager runs one capture job at a time (`ecocash-capture`).
   First it checks that the phone is paired; if not, it ends without reading
   the inbox. It works for the device the phone is at that moment. A job woken
   by an SMS, or following a pairing, waits 3 seconds first and looks again up
   to three times, because the Messages app may not have saved the message yet.
3. **Inbox read.** The job reads EcoCash messages not yet processed, up to
   200 at a time: first any whose inbox id is old but whose time is new (a
   reused id), in time order, then the rest in inbox id order, so a batch
   cut at 200 never skips one. A message counts as new when its
   inbox id is larger than the largest seen, or its time is later than the
   latest seen, so a phone clock moved back cannot hide a message. Only
   messages from the
   accepted senders are asked for, compared ignoring capitals and spaces at
   the ends (the same rule as the receiver), so messages from anyone else are
   never read, except the debug test sender's (see below).
4. **Dart.** The batch is handed, in memory, to Dart running with no screen.
   `processInboxBatch` parses each message and returns counts by type and
   the last reference. No text comes back. If Dart's count does not match
   the batch, the run records `dart_failed`.
5. **Save.** The position moves forward only after Dart has answered, and in
   the same write as the totals. The position is worked out from the
   messages read: the largest inbox id and, separately, the latest time.
   If anything fails, or the inbox gives no
   answer, the run records an error code and the same messages are read next
   time. A save that does not reach the disk is recorded as `store_failed`
   (but see the known limits). Each save names the run's device. Once the
   phone has been paired again, a run of the old device saves nothing more.

**Where capture starts** is set by the pairing: after the largest inbox id and
the latest time that were in the inbox just before the pairing code was sent,
both read together in one query. So old history is not imported, and a message
that arrives while the pairing is under way is still captured. An inbox that
cannot be read stops the pairing; it never counts as an empty inbox.

| File | What it holds |
| --- | --- |
| `core: lib/src/capture/inbox_batch.dart` | `processInboxBatch`: a batch of inbox messages in, a summary of counts out. Pure Dart |
| `agent_app: lib/capture_entry.dart` | The Dart entry point the job starts; passes each batch to `processInboxBatch` |
| `agent_app: lib/debug_capture_screen.dart` | Debug screen: the pairing, permission, last run, totals since the pairing, last reference, the deleted-message check. Refreshes itself when a background job changes |
| `agent_app: lib/main.dart` | Queues a catch-up on app start, runs the pairing check and chooses the screen |
| `agent_app: test/arrival_lines_test.dart` | Tests the debug screen's deleted-message lines and its self-refresh, including a change reported during a refresh |
| `SmsWakeReceiver.kt` | The receiver: checks the sender and the pairing, queues the job, records the arrival time and queues the delayed check |
| `CaptureWorker.kt` | The job: reads the inbox, runs Dart, saves the result, then runs the deleted-message check |
| `InboxReader.kt` | Inbox queries: messages after a position, the newest position, a count, and the ids and times since a moment (for the check) |
| `CaptureStore.kt` | What the app keeps between runs (see below), including the pairing and the captured rows saved with each batch; the status is read as one snapshot |
| `ArrivalMatcher.kt` | The deleted-message check's decision: read, waiting, pending or deleted for each arrival. Pure Kotlin, numbers only |
| `ArrivalCheckWorker.kt` | Runs the check, after each capture run and 150 s after the latest arrival; retries while anything is left or a check failed |
| `ArrivalLedger.kt` | The check's bookkeeping: arrival ids, the snapshot a check starts from, applying the verdicts and pruning the proof. Pure Kotlin, numbers only |
| `ArrivalMatcherTest.kt` | 22 unit tests for the matcher (`.\gradlew.bat testDebugUnitTest` in `agent_app\android`). On a fresh clone, run `flutter build apk --debug` in `agent_app` once first: Flutter writes the git-ignored Gradle wrapper and `local.properties` |
| `ArrivalLedgerTest.kt` | 18 unit tests for the bookkeeping, including the clock moving back, the clock moving forward, a long pause before judging, a capture run in progress, a deferred arrival's proof after the clock moved back, and a deferred arrival whose message was not read |
| `SenderRules.kt` | The accepted senders |
| `MainActivity.kt` | The SMS permission request, the debug screen's status, `statusChanged` when a background job changes, and the phone's part of a pairing |

**Kept on the phone** (app-private storage, not backed up): the position
(the largest inbox id and the latest time processed, kept separately),
totals by type, the last
reference, and the last run's time, trigger, count and error code. For the
deleted-message check: up to 500 arrivals still waiting to be judged (an id
and a time each) and the next arrival id, the captured rows (inbox id and
inbox time) not yet used to close an arrival, kept while within 60 seconds
of an arrival still to judge or less than 2 minutes old, the count of
messages deleted before reading, the arrival time of the last one, and how
many arrivals were dropped because the list was full. A new pairing removes all
of this except the next arrival id, so an id is never used twice, and sets a new
position. What the pairing itself keeps is listed under "Pairing on the phone".
**Never kept:** message text, names, numbers or amounts.

**Logs** hold only counts, inbox ids, triggers, times, error codes, why a
pairing ended, and at most the first 8 characters of a device id.

**The debug test sender.** A debug build also accepts one test phone number,
read from the git-ignored `local.properties`. In a debug build, every message
from that number is read in memory, personal ones included, so use a phone
that only sends test messages. A release build has none.

**Known limits:**

- After a force-stop, Android wakes nothing until the app is opened; the next
  app start catches up.
- Duplicates are caught only within one batch until transactions are stored.
- If a save fails after Android has already taken it into the app's memory,
  a later save can still write it, so that batch may not be read again.
  Today only counts are affected. The transaction store must save the
  position in the same database transaction as the transactions.
  This also holds for the deleted-message check: a verdict that did not
  reach the disk can look settled. The next successful save writes it,
  since the whole file is written each time; if the app is stopped first,
  the old arrivals come back and are judged again at the next SMS or app
  start.
- A batch can go over 200 messages only when messages share the same
  millisecond.
- A message already in the inbox just before the pairing counts as old history
  and is never read.
- Messages that capture has not read yet when the app learns that its pairing has
  ended are not read any more, also those from before the end. Task 8 decides on
  one last catch-up under the old device id.
- A run under way when the phone ends may finish, also with messages that arrive
  in those few seconds. The server refuses what came after the end.
- A message with a reused inbox id is caught by its time only. It can still
  be missed if the phone's clock was moved back, or if a message just read
  is deleted and its id reused within the same millisecond; the
  deleted-message check then counts it as deleted before reading, which at
  least shows the message was missed.
- An unknown message is counted, but its skeleton is not kept yet.
- Tested on Android 10 only (the Samsung); Android 13+ is Task 4b.

### Pairing on the phone

Ties the phone to one line, and decides whether it may capture. The server's
side is in section 7. The app has no owner sign-in and no password: the phone
gets its own anonymous account, and the owner's one-time code binds that account
to a line.

**The three states**, kept in Kotlin so that background work knows them without
Dart or a connection:

| State | What the worker sees | Capture |
| --- | --- | --- |
| not paired | the pairing screen | off |
| paired | the capture status (the debug screen for now) | on |
| ended | the pairing screen with the reason, and a button to the capture status | off |

Stored values that are damaged or unknown count as not paired, so they never
lead to capture. The phone cannot unpair itself: only the owner can end a
pairing, by unpairing the phone, pairing another one or archiving the line. It
also ends when the phone's sign-in is gone.

**What happens on "Pair":**

1. **Code.** Spaces and dashes are taken out and capitals made small. What is
   then not 32 hex characters is refused without asking the server.
2. **SMS access.** Without it, there is no pairing.
3. **Sign-in.** Normally done when the app opened; otherwise now.
4. **Start.** The newest inbox position is read and saved, before the code is
   sent.
5. **Claim.** The code goes to `claim_pairing_code`, with the phone's model,
   Android version and app version.
6. **Save.** The device id, the time, the start of capture and the removal of
   everything from before go to the disk in one write. Then a capture run is
   queued.

**When the answer is lost**, the server may already hold the phone as paired. The
app then asks for its own device rows. An active one finishes the pairing with
the start saved in step 4, so nothing that arrived meanwhile is missed. If that
question fails too, the screen says "No connection" and keeps the code in the
field; the next try, or the next app start, asks again. After any other answer
the field is emptied.

**At every app start** the app compares its state with its own device rows on the
server:

| Phone says | Server says | Result |
| --- | --- | --- |
| paired | this device is active | nothing changes |
| paired | this device is replaced or unpaired | ended, `unpaired` |
| paired | this account has no such device, or the phone's sign-in is gone | ended, `sign_in_lost` |
| not paired or ended, with a claim whose outcome is open | an active device | the pairing is finished |
| anything | no clear answer | nothing changes: a paired phone keeps capturing without a connection |

Every question to the server has a limit of 15 seconds.

**Keeping the sign-in.** The sign-in is the phone's identity. `supabase_flutter`
2.18.6 forgets it after almost any refusal to renew it, even "too many requests".
`SessionGuardClient` stands in between: only an answer that clearly says the
sign-in is gone gets through; every other refusal is passed on as a temporary
error, so the package keeps the sign-in and tries again.

**Kept on the phone:** the state, the device id, when it was paired and ended and
why, the start of a claim whose outcome is open, and the last 10 earlier devices
with their times. Kotlin keeps these in the same file as the capture state. The
sign-in is kept by `supabase_flutter` in a file of its own. Both are app-private
and excluded from backup and from transfer to another phone. **Never kept:** the
pairing code. **Never logged:** the code, the key, the sign-in, or more than the
first 8 characters of a device id; the screen shows no more of it either.

**Which server.** The address and the publishable key are built in with
`--dart-define-from-file=config/supabase.local.json`. That file is git-ignored;
`supabase.example.json` shows its form. Without usable values the app says that
it isn't set up. HTTPS is accepted in every build; HTTP only in a debug build and
only to the phone itself, which `adb reverse tcp:54421 tcp:54421` leads to the
computer's local stack. There is no hosted server yet.

| File | What it holds |
| --- | --- |
| `agent_app: lib/pairing/pairing_code.dart` | What counts as a pairing code |
| `agent_app: lib/pairing/supabase_config.dart` | Checks the built-in address and key |
| `agent_app: lib/pairing/session_guard_client.dart` | Keeps the sign-in through unclear refusals |
| `agent_app: lib/pairing/pairing_server.dart` | The only file that talks to Supabase: sign-in, claim, own device rows. Only the open app uses it, never the background job |
| `agent_app: lib/pairing/pairing_phone.dart` | Dart's side of the channel to Kotlin (`floatwatch/pairing`) |
| `agent_app: lib/pairing/pairing_service.dart` | The order of the steps, and the check at app start |
| `agent_app: lib/pairing/pairing_screen.dart` | The screen and its messages |
| `PairingState.kt` | The rules for the three states, and what a new pairing does with every stored value. Pure Kotlin |
| `PairingStateTest.kt` | 41 unit tests for those rules |
| `agent_app: test/` | One test file for each Dart file above, and `start_routing_test.dart` for the choice of screen. `support/fake_pairing.dart` stands in for the server and the phone. With the debug screen's tests: 373 |
| `src/main/res/xml/data_extraction_rules.xml` | Excludes everything from backup and transfer (Android 12 and later) |
| `src/debug/res/xml/network_security_config.xml` | Debug builds: HTTP to `127.0.0.1` and `localhost` only |

**When two things happen at once:**

| At the same time | Result |
| --- | --- |
| An SMS arrives during the pairing | the receiver does nothing, but the message is past the saved start, so the run after the pairing reads it |
| An SMS arrives just before the pairing is saved, and reaches the inbox just after | that run waits and looks again up to three times |
| The claim works but its answer is lost, or the app is stopped before it is saved | finished at the next try or app start, with the first start |
| A claim that timed out reaches the server during a second try | the server lets one win; the app then finds its active device |
| "Pair" is tapped twice | the second tap gets the result of the first |
| A sign-in is slow and "Pair" is tapped | the sign-in under way is used; a second one would make another account |
| An old "ended" answer arrives after a new pairing | nothing changes, because it names the old device |
| The phone is paired again during a capture run or a deleted-message check | the old one saves nothing |
| The phone ends between the receiver's check and its save | the state is checked again under the lock, and nothing is recorded |

**Checked on the Samsung** (Android 10) on 31 December 2026 against the local
stack: a claim whose answer was lost, a message before, during and after the
pairing, capture with the app closed, unpairing, pairing again, and a start
without a server. The phone's log was searched for the code, the key and the
session token: none found. On 1 January 2027 a lost sign-in was checked too, by
resetting the local database. Being replaced by another phone and the backup
rules were not tried on a phone.

**Known limits (pairing):**

- The phone learns that it has ended only when the app starts. Coming back to an
  app still in memory is not a start, so on a counter phone it can take days.
  Until then it shows the capture status and goes on capturing; the server
  refuses what came after the end.
- When starting the connection takes more than 15 seconds on a paired phone, the
  check is not made until the next app start.
- A permanent refusal by the sign-in server, other than "gone", looks like "No
  connection". Clearing the app's data ends it.
- `SessionGuardClient` causes more tries: after "too many requests" the package
  asks again several times. Task 8 should consider waiting a minute.
- With a slow phone clock, an expired sign-in is renewed too late, by about as
  much as the clock is behind. In that gap, pairing and the check fail; nothing
  is ended.
- **Before upgrading `supabase_flutter`:** if a new version cannot read the saved
  sign-in, it starts without one, and every paired phone ends with
  `sign_in_lost`. Test an upgrade on a paired phone first.
- If closing a failed start of the connection fails too, every later try fails
  until the app is restarted.
- The saved start stays after a refused code. A later typing mistake then asks
  the server first, and offline it says "No connection".
- After "No connection" the code stays visible until the next try or until the
  screen closes. It works once, within its 10 minutes.
- A message that arrives during a pairing is captured, but the server will refuse
  it (`before_pairing`) when it is from before the minute in which the server
  paired the phone. After a slow or lost answer that can be minutes. Task 8
  decides what to do with it.
- No arrival is recorded before the phone is paired, so a message deleted during
  the pairing is not flagged.
- Arrivals still waiting when a phone ends are never judged; the next pairing
  removes them.
- Only the last 10 earlier devices are remembered. The server never makes an
  ended device active again.
- When a pairing or its end does not reach the disk, only the running app knows of
  it. The app saves it again each time it reads its pairing state: at app start,
  after the check, and at every tap on "Pair". After a pairing, the capture run
  writes it too. If Android stops the app before one of these works, the phone is
  as it was before: an unfinished pairing is finished at the next app start, and a
  phone that had ended captures again until the next app start ends it once more.
- On Android 7, saving again can report success while the disk is still behind.
  After a pairing, the capture run puts it right. After an end no run follows, so
  the disk can go on saying "paired" until another value is saved; if the app is
  stopped first, the next app start ends the phone again.
- The sign-in is not encrypted beyond Android's own protection of app storage.
- Development only: after `npx supabase db reset`, a phone that was never paired
  still holds an account that is gone. Pairing fails for up to an hour; clearing
  the app's data is quicker.

**For Task 8:** uploading in the background needs the sign-in too. Two copies of
the app must never both renew it: each renewal replaces the one before, and the
phone could lose its identity.

### The deleted-message check

Finds an EcoCash message that arrived but was deleted before FloatWatch could
read it, and shows it on the debug screen with its arrival time.

1. **Arrival.** When the receiver accepts an SMS on a paired phone, it records the arrival:
   an id (one more than the last) and the time, two numbers and nothing
   else. It queues a check for 150 seconds later. Each new arrival moves
   that check back, so it runs after the latest one.
2. **Proof of reading.** Each batch capture saves also stores the id and
   time of every row in it, in the same write as the position, so the proof
   survives a crash, a stopped run or a later deletion. A row is kept while
   it is within 60 seconds of an arrival still to judge, or less than 2
   minutes old (its arrival may not be recorded yet); never dropped to save
   space.
3. **Check.** At the end of every capture run, and in the delayed check, in
   three steps:
   - **Snapshot.** The last arrival id handed out and the time.
   - **Inbox read.** Only the ids and times of EcoCash messages in the inbox
     (never the address or the text).
   - **Judge.** In one locked step with capture's saves held back, it reads
     the arrivals and proof as they are at that moment, judges only the
     arrivals recorded before the snapshot, at the snapshot's time, and
     saves the verdicts. An arrival recorded during the read, a clock that
     jumps either way, or a long pause before judging can therefore never
     make an arrival look older than the inbox list it is judged against.
     Such arrivals wait for the next check. They still take part in the
     matching, so no judged arrival can take their message, but they get
     no verdict until the next check. Their own message may lie outside
     this check's read, so they can hold an arrival's deletion back for a
     fresh read, never cause one. If a capture run is in
     progress, it judges nothing and tries again later; the capture run
     makes its own check once its batches are saved.

   Oldest arrival first, each takes the earliest free message within 60
   seconds, captured or not yet captured, so as many arrivals as possible
   are accounted for. Each is judged:
   - **read**: it took a captured row. That row is used up, so it can never
     close another arrival;
   - **waiting**: it took a row still in the inbox that capture has not
     reached yet. Capture will read it, so the arrival waits, however old
     it is;
   - **deleted before reading**: neither, and older than 2 minutes (the
     Messages app may still be saving a younger one).
4. **Follow-up.** While anything is waiting, too young to judge, left
   for the next check or held back by a capture run in progress, or a
   check failed, the delayed
   check tries again, first after 150 seconds and then with longer gaps (at
   most 5 hours). A new SMS starts it afresh, and a capture run whose own
   check left something queues one if none is queued. The delayed check only
   repeats the check: capture itself runs again only on the next SMS or app
   start.

**Not covered:** a message deleted from the inbox after FloatWatch has read
it. Its numbers are already captured.

**Known limits (deleted-message check):**

- After a force-stop, Android sends no SMS broadcast, so no arrival is
  recorded and a deletion goes unseen (device test 5).
- Waiting arrivals survive a reboot but are lost on uninstall or clear data.
  After a reboot they are judged by the delayed check, the next SMS or the
  next app start.
- A broadcast Android sends twice (after a crash or reboot) records two
  arrivals for one message, so one is flagged by mistake.
- With two messages close together, "last at" may show the other message's
  time; the count is right.
- After the phone's clock is moved back, an arrival "in the future" waits
  until the clock catches up.
- A message with no recorded arrival (for example one that came while the
  app was force-stopped, and was captured at the next app start, or one that
  came during a pairing) can stand
  in for a deleted one within 60 seconds. That misses a flag; it never raises
  a false one.
- If capture keeps failing, an arrival stays "Waiting to confirm": shown, not
  hidden. The delayed check keeps retrying, at most 5 hours apart.
- Captured rows have no count limit: they are kept while within 60 seconds
  of an arrival still to judge, or less than 2 minutes old, so how many
  depends on how fast messages arrive.
- Captured rows can stay after no arrival needs them, until the next
  capture with messages or the next check that has arrivals to judge. They
  are ids and times only, in app-private storage.
- If the phone's clock jumps forward more than 2 minutes in the
  milliseconds between capture saving a message and the receiver recording
  its arrival, the proof can be dropped and the arrival flagged by mistake.
- After the phone's clock is moved back, a message captured before the
  receiver has recorded its arrival can close an older arrival instead;
  once its arrival is recorded, it can then be counted as deleted although
  it was read.
- If EcoCash's stored address does not match the accepted sender, every
  message looks deleted. A flood of flags means an address mismatch (a Task
  4b check).
- The debug screen refreshes itself only while it is visible; there is no
  timer.
- An inbox message is its id and its time together. Android can give a new
  message the id of a deleted one; with its new time it is a new message
  and its own proof of reading.
- The receiver writes each arrival with a synchronous save (`commit()`) on
  purpose, so it is on disk before Android can stop the app. The file holds
  at most 500 pairs of numbers, well inside a receiver's time limit.

---

## 7. Database: identity and access

Decides who is who, and who can see what. It runs on the local Supabase stack
only. The Agent app uses it to sign in, pair and learn that it has ended (see
"Pairing on the phone" in section 6); the Owner app does not use it yet.

### Who is who

| Who | How the database knows | What they can see |
| --- | --- | --- |
| Owner | signed in, not anonymous, with a row in `owners` | their own row, their lines (archived too), those lines' phones and those lines' ledger rows (section 8) |
| Phone | signed in anonymously, with a row in `devices` made by claiming a code | its own device rows and, while active, five columns of its line |
| Anyone else | signed out, anonymous and never paired, or signed in without an owner row | nothing |

A phone is bound to one line, and through the line to one owner. Its proof is
its own sign-in.

### The parts

All under `backend/supabase/`:

| File | What it holds |
| --- | --- |
| `migrations/20261228154833_identity_tables.sql` | The four tables, their checks and indexes, and two helpers in the schema `internal`, which the apps cannot reach |
| `migrations/20261228161950_identity_policies.sql` | The row-level security policies, and what signed-in users may read and write |
| `migrations/20261228201734_pairing_functions.sql` | The five functions the apps call |
| `dev/create-test-pairing.ps1` | Development only: plays the owner until the Owner app can (see below) |
| `tests/01_two_owner_isolation_test.sql` | Neither owner can see or change anything of the other's (81 checks: 52 for this section, 29 for the ledger) |
| `tests/02_owners_and_lines_test.sql` | What an owner can do with their own row and lines (68) |
| `tests/03_pairing_test.sql` | Codes, claiming, replacing, unpairing, archiving (62) |
| `tests/04_phones_and_outsiders_test.sql` | What phones and outsiders see, and every right read from the database's own catalog (57) |

| Table | One row is | Who writes it |
| --- | --- | --- |
| `owners` | an owner | the owner; only the display name can change |
| `lines` | an EcoCash line | the owner, while it is not archived |
| `devices` | one pairing of a phone with a line: `active`, `replaced` or `unpaired` | the functions only |
| `pairing_codes` | a one-time code, stored as its SHA-256 hash | the functions only |

| Function | Who calls it | What it does |
| --- | --- | --- |
| `create_pairing_code` | owner | returns a new code once and cancels older unused ones for that line |
| `claim_pairing_code` | phone | pairs the phone with the code's line |
| `unpair_device` | owner | ends a phone's access; safe to repeat |
| `archive_line` | owner | archives a line, unpairs its phone and cancels its open code; safe to repeat |
| `get_device_line` | phone | returns `id`, `provider`, `open_time`, `close_time` and `open_days` of its line |

A phone uses `get_device_line` because policies choose rows, not columns, and
owners and phones share one database role. The Agent app does not call it yet: to
learn that it has ended it reads its own rows in `devices`, which also tell an
ended device from an unknown one.

**A pairing code for a test phone:**

```
powershell -ExecutionPolicy Bypass -File C:\dev\fw\backend\supabase\dev\create-test-pairing.ps1
```

It creates an invented owner and one line (code `099999`) when they are missing,
and prints a new code and until when it is valid. With `-Unpair` it unpairs the
phone on that line instead. It works only on the container
`supabase_db_floatwatch` in this computer's own Docker, calls the real functions
as that owner, prints no key and deletes nothing. Do not save its output: the
code is a secret until it is used.

Run `npx supabase db reset` before the database tests when a test phone has been
paired. Some of those tests expect an empty database, and the reset ends that
phone's pairing.

### How pairing works

1. **Code.** The owner's app asks for a code: 32 hex characters (128 random
   bits), valid for 10 minutes. The database keeps only its hash.
2. **Claim.** The phone signs in anonymously and sends the code. A wrong, used,
   expired or cancelled code, or one for an archived line, always gives the
   same error, `pairing_code_invalid`.
3. **Replace.** If the line already has an active phone, that phone becomes
   `replaced` at the exact time the new one is paired.
4. **End.** A replaced, unpaired or archived phone loses its line at once. It
   still reads its own device row, so the app can learn that it has ended. It
   can pair again, which adds a new row and keeps the old one.

### Rules the database holds

- Every table has row-level security on. The `anon` role has no rights, and no
  API role can delete or truncate.
- One live line per provider and code, one active phone per line, one active
  line per phone, and one open code per line. Each is a unique index, so it
  holds even if a function has a bug.
- Nobody can change a line's `id` or `owner_id`. Archiving happens only through
  `archive_line`, and nothing undoes it.
- "Not yours" and "does not exist" give the same error.
- Opening hours are Zimbabwe local time. Closing earlier than opening means
  after midnight. Opening and closing cannot be the same time; all day is
  00:00 to 23:59.

### When two things happen at once

Every function that changes something locks the line first. Only then does it
judge the request and read the real clock. Calls for one line therefore take
turns.

| At the same time | Result | Checked on |
| --- | --- | --- |
| Two phones claim one code | the second gets `pairing_code_invalid` | real stack |
| Claim and archive | claim first: the archive unpairs the new phone. Archive first: the claim fails | real stack |
| One phone claims codes for two lines | the second gets `already_paired`; its code stays unused and that line keeps its phone | real stack |
| One phone sends the same claim twice | the second gets `already_paired` | auditor |
| Claim and a newer code | claim first: the phone is paired and the new code is valid. New code first: the old code fails | auditor |
| Claim and unpair of the current phone | the new phone ends up active either way | auditor |
| Create a code and archive | no usable code remains either way | auditor |
| Owner edits a line while it is archived | archive first: the edit waits, then changes nothing. Edit first: the edit is kept, then the line is archived | auditor |
| Two codes created for one line | one stays open | auditor |
| A code expires while its claim waits | the claim fails | auditor |
| Two owners register one line code | the second is refused | auditor |

"Real stack" means two connections on the local Supabase stack (Postgres 17).
"Auditor" means two connections on the auditor's Postgres 16 with a stand-in
for `auth.users`, running the same SQL. An owner editing a line while a phone
reads it was not checked with two connections: Postgres always shows a reader
the old row or the new one, never a mix.

pgTAP uses one connection, so it proves the rules and indexes but not the
waiting. The real-stack races above are part of the race script in section 8.
Nothing repeats the "auditor" races automatically. Run the script, and repeat
those races, after any change to the functions.

**Known limits:**

- An owner can register someone else's line code first and block them. Support
  has to resolve it.
- A refused line code reveals that the code is already registered.
- `09990` and `009990` count as different codes, so a dropped or extra leading
  zero registers a different line.
- An archived line is read-only and cannot be brought back. A correction goes
  through support. Its code can be used for a new line.
- A sign-in account with an owner or device row cannot be deleted. The account
  deletion that the app stores require is a later task.
- If a claim succeeds but the reply is lost, a retry gives `already_paired`.
  The app then reads its own active device row.
- An expired code still counts as open until a newer code or archiving cancels
  it. It can never be claimed.
- If one account, at the same instant, claims a code with an old anonymous
  token and adds an owner row with a new one, it can become both. It still sees
  only its own data.
- A phone account later turned into a normal account stays paired with its
  line until it is replaced, unpaired or archived. It cannot become an owner.
- Changes an owner makes to their row or lines are not logged yet. The audit
  log is Phase 3.
- Used, cancelled and expired codes are never removed. They are small rows
  with no plain code in them.
- Becoming an owner needs a token whose `is_anonymous` claim is exactly false.
  If a future Supabase token change drops the claim, owner sign-up stops at
  once and nothing is exposed. The fix is then a new migration, decided at that
  time.
- **Before hosting:** anonymous sign-in needs abuse protection, such as a
  captcha, and it must be switched on in the hosted project too. Anonymous
  accounts that never pair will pile up and need a clean-up. Anyone can sign up
  and become an owner, and the local stack does not ask them to confirm their
  email address, so who may sign up has to be decided. Nothing limits how many
  lines or codes one owner can make.

**For later tasks:**

- `service_role` (the server key) has no rights on any table, the ledger
  included, on purpose. A task that needs them grants them in its own migration.
- The rights checks in test file 04 also cover new tables and functions. A new
  table needs row-level security on and its default rights revoked, or file 04
  fails.

---

## 8. Database: transaction ledger

Keeps every transaction a phone sends, exactly as it was sent, and never lets
it be changed. It runs on the local Supabase stack only; no app uses it yet.
Float and calculated cash are worked out later, in other tables (Phase 3).

### The parts

All under `backend/supabase/`:

| File | What it holds |
| --- | --- |
| `migrations/20261229002232_ledger_tables.sql` | The four tables with their checks, the hash chain, the append-only triggers and the alert trigger |
| `migrations/20261229003758_ledger_policies.sql` | What owners may read |
| `migrations/20261229005912_upload_batch.sql` | `upload_batch` and its helpers |
| `tests/01_two_owner_isolation_test.sql` | Its last 29 checks: neither owner can reach the other's ledger rows |
| `tests/05_ledger_tables_test.sql` | The tables' own checks, the hash chain and append-only (115 checks) |
| `tests/06_upload_rules_test.sql` | Who may upload, the time rules, duplicates, conflicts and bad items (123) |
| `tests/07_unknown_messages_test.sql` | The skeleton guard, the fingerprint and the alert (71) |
| `race-checks/run-races.ps1` | 20 races with two real connections (see below) |

| Table | One row is | Who can read it |
| --- | --- | --- |
| `transactions` | one EcoCash transaction | the line's owner |
| `unknown_messages` | the masked skeleton of a message the parser did not know | the line's owner |
| `ledger_conflicts` | a known reference sent again with other figures, or already held by another line; names of fields only, never values | the line's owner, except `existing_transaction_id` |
| `support_alerts` | one unknown format seen on two or more lines | nobody yet |

- **Writing:** only `upload_batch` adds rows. A phone cannot read any of the
  four tables; the function's answer tells it what happened.
- **Append-only:** triggers refuse every update, delete and truncate on the
  first three tables, for the database's own administrator too, unless they
  first switch the triggers off. For transactions, the hash chain is there to
  show that; the other two tables have no chain. A retention rule will one day
  replace the triggers, in its own migration.
- **No private data:** no table has a column for SMS text, a customer name or a
  customer number. Agent codes are kept for agent transfers only.

### How an upload works

A phone calls `upload_batch(p_device_id, p_items)` with at most 200 items. Each
item is a transaction or an unknown message. The function works in this order:

1. **Caller.** The device row must belong to the signed-in phone. "No such
   device" and "not yours" are one error.
2. **List.** It must be a list, and not too long.
3. **Locks.** First the line; then the device row is read again; then the line's
   code; then the fingerprints of the batch's unknown messages, in sorted order.
   Every batch takes its locks in this one order, so two batches can wait for
   each other but never block each other for good.
4. **Clock.** It is read after the waiting. A phone that ended more than 7 days
   ago is refused.
5. **Items.** Each one is handled on its own, so a bad item never stops the
   others. The format is judged first, then the times.

The line and its code come from the database, never from the phone. The
reference time is worked out from the reference, so a phone cannot send a
different one. An item must have every key and no others; optional values are
sent as null.

**Answers,** one per item, in the same order. `index` starts at 0:

| Result | Meaning |
| --- | --- |
| `stored` | a new row |
| `duplicate` | already stored: the same figures, or for an unknown message the same `client_item_id`; nothing changes |
| `conflict` | the reference is known, but the figures differ or another line holds it. The stored row stays as it was, and one row goes into `ledger_conflicts` |
| `rejected` | not stored, with a `reason`: `bad_format`, `before_pairing`, `after_end` or `future_time` |

**Errors** fail the whole batch, and nothing is stored:

| Error | Meaning |
| --- | --- |
| `not_allowed` | not this phone's device row |
| `bad_request` | the items are not a list |
| `batch_too_large` | more than 200 items |
| `upload_window_closed` | the phone ended more than 7 days ago |
| `upload_failed` | anything unexpected. The database log gets only Postgres's error code |

### Time rules

They use the time inside the reference, read as Zimbabwe time, or the SMS time
for an unknown message.

- **Before pairing:** nothing from before the minute the phone was paired.
- **After the end:** a replaced, unpaired or archived phone may still send what
  happened up to the end of the minute it ended in, for 7 days.
- **Future:** no time more than 5 minutes ahead of the database's clock.

### One reference, one row

- A reference is unique on a line, and also among all rows stored under the same
  line code, whichever line they are on. An archived line and a new line with
  its code can never both hold it. Unique indexes decide this.
- When another line holds the reference, the answer is always `conflict`, with
  `line_id` as the only field named. The figures are never compared, so a new
  owner of a code learns nothing about the old owner's.
- An agent transfer between two lines has one reference on both phones. The line
  codes differ, so both are stored.

### The hash chain

Each row holds a hash of its own content and of the row before it on the same
line, so a changed, added or removed row can be detected. Rows are numbered by
`seq`: 1, 2, 3 and so on per line, in upload order, not in EcoCash order.

The hash is SHA-256 of this text, version 1, written as one line:

```
v1|id|line_id|device_id|seq|provider|line_code|reference|type|currency
|amount_cents|net_sent_cents|balance_cents|commission_cents|counterparty
|counterparty_agent_code|reference_time|sms_time|received_at|uploaded_at
|prev_hash
```

An empty value is an empty field. Times are UTC with microseconds, such as
`2026-11-18T16:49:00.000000Z`. A line's first `prev_hash` is 64 zeros. A trigger
fills in `seq` and both hashes.

`internal.verify_ledger_chain(line_id)` returns the first `seq` that is wrong,
or null when the chain is whole. The apps cannot call it.

### Unknown messages and the alert

- **Guard.** A skeleton may hold only what masking can produce: at most 500
  characters and an optional `[cut]`, ASCII letters, common punctuation, and 9
  as the only digit. A real number can therefore never be stored, even if
  masking breaks.
- **Fingerprint.** The database works it out: every run of digits becomes one
  `9`, every run of `W` words becomes one `W`, and the result is hashed. Two
  messages with the same wording then match, whatever the amounts and names.
- **Alert.** When one fingerprint appears on two or more lines within 24 hours,
  one row goes into `support_alerts`, and no second one for the next 24 hours.
  The hours are counted by upload time. Nothing sends the alert anywhere yet.

### When two things happen at once

| At the same time | Result |
| --- | --- |
| One phone sends the same reference twice | `stored`, then `duplicate` |
| The same, but the first upload is undone | the second is `stored` |
| One phone sends two different batches | both stored, no gap in `seq` |
| An archived line and the new line with its code send one reference (both orders) | the first is `stored`, the second gets `conflict` |
| Upload and archive | upload first: stored, then archived. Archive first: the rules for an ended phone apply |
| Upload and a new phone claiming the line | the same |
| The owner unpairs the phone, then it uploads | the rules for an ended phone apply |
| The owner corrects the line code, then an upload | every row gets the new code |
| Replaced and new phone send one reference, in the minute of the swap | `stored`, then `duplicate` |
| Two lines send one new format | both stored, exactly one alert |
| The 7-day window ends while a batch waits | `upload_window_closed` |
| Two lines with one code send 50 references in opposite order, 40 times | no deadlock, each reference stored once |
| Two lines send 50 new formats in opposite order, 40 times | no deadlock, one alert per format |

**Where checked:** every row above, and the four real-stack races of section 7,
on the real stack (Postgres 17): 20 of 20 OK on 29 December 2026. In each held
race, Postgres itself confirmed that the second connection was waiting for the
first. The auditor ran the same script on their own Postgres, also 20 of 20, and
then took safeguards out one at a time: without the line, code or fingerprint
locks in `upload_batch`, or with the clock read too early, the matching cases
failed. The alert trigger's own lock is a second safeguard: without it all 20
still pass, because `upload_batch` already holds that lock.

**To run it** (after any change to the functions, the triggers or the locks):

```
powershell -ExecutionPolicy Bypass -File C:\dev\fw\backend\supabase\race-checks\run-races.ps1
```

**It wipes the local database,** before and after, because ledger rows cannot be
deleted. It works only on the local container `supabase_db_floatwatch`, and saves
its result to `notes\last-race.txt`. GitHub also runs it on pull requests that
change the backend (see section 10).

### What reaches the logs

Checked on 29 December 2026 through the real local API, with one upload that
worked and one made to fail with the item's figures in its error text. The phone
was told `upload_failed` and nothing more. The amount, the balance, the skeleton
and the references were found 0 times in the logs of all 12 containers of the
stack. The script for this check is not in the repository.

This holds for the current settings only. Two Postgres settings would write
whole batches to the log, so they must stay off, on a hosted project too:

- `log_min_duration_statement` (logs slow queries);
- `log_parameter_max_length_on_error` (logs the values of a failed call).

If `auto_explain` is used, `auto_explain.log_parameter_max_length` must be 0.
Check the hosted project's defaults before hosting.

**Known limits:**

- Reference times come from the phone and cannot be proven, so a tampered phone
  could backdate. The 7-day window and, later, the balance check limit the
  damage.
- The chain is not a signature. Someone with full database rights could rebuild
  it, and deleting the newest rows leaves a chain that still looks whole.
  Keeping the latest hash somewhere else is a Phase 3 decision.
- A mistyped or reused line code can block a reference. The line that sends it
  second gets `conflict`, and its ledger does not show the transaction.
- The parser accepts an amount of 0.00, a net sent above the amount, and figures
  of 10^12 cents or more. The ledger answers `bad_format`. A later task makes
  the parser treat such messages as unknown.
- The skeleton guard stops real digits, not a name written in ASCII letters.
  Only masking does that.
- A skeleton with the Turkish letter `İ` is refused, because masking can leave a
  character outside ASCII. The masking is fixed in a later core task.
- Skeletons cut at 500 characters may get different fingerprints for one
  wording, because the cut falls in different places.
- `W. W` stays two runs, so a name with a full stop gives another fingerprint.
- All empty messages share one fingerprint, so two lines with an empty message
  raise an alert.
- A new fingerprint rule needs a migration that drops and adds the `fingerprint`
  column and its index. Replacing the function alone leaves the stored values as
  they were.
- Many lines that upload one new format at the same moment wait briefly for each
  other.
- `select *` on `ledger_conflicts` is refused, because owners may not read
  `existing_transaction_id`. The Owner app must name the columns.
- A call typed into a SQL window with its items written out puts those items in
  the log when it fails. Never type real items there.
- When Postgres itself stops a slow call, the phone gets Postgres's own message,
  code `57014`, instead of `upload_failed`. Nothing is stored.
- A body that Postgres cannot read, such as one with the escape `\u0000` or a
  device id that is not a uuid, fails before `upload_batch` starts. The phone
  gets Postgres's own code (`22P05` or `22P02`), and the log can hold a short
  piece of that body. The app never sends such text: masking removes it, and the
  other texts have fixed forms.

**For Task 8** (the phone's upload queue):

- Queue each item with the device id it was captured under. A phone that pairs
  again gets a new device id.
- Match answers to items by `client_item_id`, and keep that id for every retry.
- Send again later: `future_time`, `upload_failed`, code `57014` and any call
  without an answer. What was already stored comes back as `duplicate`.
- Treat any other error code like `upload_failed`.
- If a batch keeps failing in one of these ways, send its items one by one, so
  that one item cannot hold up the others.
- Final, do not send again: `stored`, `duplicate`, `conflict`, `before_pairing`,
  `after_end` and `upload_window_closed`. Keep and report the last four, so that
  no transaction disappears unseen.
- Never drop a `bad_format` item silently: keep it and report it.
- `ParsedSms.toMap()` also gives `provider` and `reference_time`. Leave them
  out, or the item is `bad_format`. Add `kind`, `client_item_id`, `sms_time` and
  `received_at`; times are UTC text ending in `Z`.

---

## 9. Test data (fixtures) and tests

The parser, masking and capture tests. The database tests are in sections 7 and 8.
All under `mobile/packages/core/test/`:

| Path | What it holds |
| --- | --- |
| `fixtures/README.md` | Fixture format, the seven message templates and the guide for masking real samples |
| `fixtures/ecocash_usd/public/` | Invented samples, committed: one file per message type, plus `unknown.json` and `sequence_01.json` (one invented trading day whose balances add up) |
| `fixtures/ecocash_usd/private/` | The owner's masked real samples. Git-ignored, on the owner's machine only; the private tests are skipped when it is absent |
| `support/fixture_loader.dart` | Finds and decodes fixture files for every test that uses them |
| `support/safe_label.dart` | Names a fixture in test output without showing private text |
| `fixtures_check_test.dart` | Checks the fixtures themselves: format, unique ids, references, that the text matches the expected values, the privacy guard on numbers, and sequence arithmetic |
| `fixtures_unique_reference_test.dart` | Checks that no two fixtures share a reference |
| `parsing/ecocash_parser_fixtures_test.dart` | Runs every fixture through the parser and compares the result |
| `parsing/ecocash_parser_rules_test.dart` | The parser rules the fixtures do not cover, including privacy and broken input |
| `parsing/ecocash_unknown_balance_test.dart` | Which balance is kept from an unknown message |
| `parsing/money_text_test.dart` | Money text to cents |
| `masking/skeleton_allowlist_test.dart` | Checks the approved words, including that none is a common given name |
| `masking/sms_skeleton_test.dart` | Checks that no name, real digit or unapproved word survives in a skeleton, for every fixture and for broken input |
| `capture/inbox_batch_test.dart` | Batch processing: senders, order, duplicates, counts, and that no text leaks into the summary |

Each fixture pairs an SMS text with the result the parser must produce.
Public fixtures use only the reserved fake ranges: customer numbers
`700000000`–`700000999`, agent codes `099900`–`099999`.

---

## 10. Automatic checks

GitHub runs the test suites itself. With the ruleset below, nothing reaches main
untested. The workflow is `.github/workflows/checks.yml`. It runs on each pull
request to main and on each push to main. Every job gets its own fresh Linux
computer.

| Job | What it runs |
| --- | --- |
| `flutter` | `flutter analyze`, then the tests of the core package and both apps |
| `kotlin` | builds the Agent app, then runs its Kotlin unit tests |
| `database` | starts a local Supabase, applies the migrations, runs the pgTAP tests |
| `races` | the race script of section 8, on a pull request that changes `backend/` or the workflow itself; otherwise it ends green at once |

- **No secrets:** the workflow has read-only rights and uses none. The private
  fixtures, the debug test sender and the server address are absent there; the
  private tests are skipped.
- **Public log:** anyone can read it. The output of `supabase start` holds local
  keys, so it is hidden. A failed start shows its last lines without any that
  could hold a key.
- **Fixed versions:** each outside action is pinned to a commit, Flutter to a
  version and its checksum, and the Supabase CLI to the lock file.

**The ruleset on main** is set in GitHub's settings, not in a file. The owner
switches it on once Task 7.5 is merged. Changes then go in only through a pull
request that is up to date with main and has all four jobs green. Nobody can push
to main directly, force a push or delete it, the owner included.

**CodeRabbit** reviews a pull request once, when it opens (`.coderabbit.yaml`). A
comment with `@coderabbitai review` asks for another review.

**Known limits:**

- The owner is the administrator and can switch the ruleset off. It stops
  mistakes, not a stolen account.
- A pull request can change `checks.yml` and so weaken its own checks. Every
  change to that file needs the auditor's eye.
- The checks show that the suites pass, not how many tests ran. A deleted test
  file is not noticed.
- `races` does not run on main. The pull request has already tested the same
  files, which holds only while the ruleset is on.
- The tools are downloaded at each run, so an outage elsewhere can turn a check
  red. Run it again; do not switch the rule off.
- A crossed race needs at least 20 of 40 rounds to overlap. A slow computer at
  GitHub could give fewer. That is a FAIL, never a false PASS.
- On Linux the race script cannot stop a program that hangs. The job then ends
  red: with FAIL, or at GitHub's 20-minute limit. It is never a false PASS, and
  GitHub throws the computer away. Before using the script on a Linux computer of
  your own, fix that first.
- Pinned versions do not update themselves. A Flutter upgrade must also change the
  version and the checksum in `checks.yml`.
- When a reset fails, the race script prints its last lines through an older,
  narrower key filter. Only local test keys could show. Widen it the next time the
  script changes.
- No test on a phone and no iOS build runs there.

---

## 11. How data flows

Before anything else, the phone is paired with its line (see "Pairing on the
phone" in section 6). *(built in Task 7, on the local stack)*

1. EcoCash sends an SMS to the line's company phone. *(EcoCash)*
2. Android wakes the Agent app, which reads only messages from `+263164USD` from the inbox (see section 6). *(built in Task 4)*
3. The parser in `floatwatch_core` turns the text into numbers, then the text, customer names and customer numbers are thrown away. *(parser built in Task 2; connected to the Agent app in Task 4, which keeps counts only)*
   For a message the parser does not recognise, the app also keeps a masked skeleton. *(function built in Task 3; not connected yet)*
4. The parsed numbers wait in a queue on the phone, then upload to Supabase; each transaction reference is stored only once per line code. *(the database side, see section 8: built in Task 6; the queue and the upload from the phone: Task 8)*
5. Supabase keeps each owner's lines separate (row-level security, see section 7) *(built in Task 5)* and works out float and calculated cash. *(Phase 3)*
6. The Owner app shows float, calculated cash, alerts and reconciliation against the worker's blind closing count. *(later)*

Float is read from the balance in each SMS. Cash is calculated, never typed
by the worker.

---

## 12. Status today

**Built:**

- environment: Flutter workspace, both starter apps, `floatwatch_core`, and the local Supabase stack;
- Task 1: fixture format, invented public samples for all seven known types plus unknowns and one sequence, fixture checks, and the masking guide;
- Task 2: the EcoCash parser, tested against every fixture;
- Task 3: masked skeletons, and the narrower rule for an unknown message's balance;
- Task 4: SMS wake-up and inbox capture in the Agent app, passing all nine device tests on the Samsung (Android 10). The app uses the parser; the masking is not connected yet;
- Task 4.5: the deleted-message check and the debug screen's self-refresh, passing the device tests on the Samsung (Android 10);
- Task 5: identity and access in the local database: owners, lines, phones and pairing codes, with row-level security;
- Task 6: the transaction ledger in the local database: append-only transactions in a hash chain, unknown messages, conflicts, the support alert table, the upload function and the race script. The database has 577 pgTAP checks in all;
- Task 7: pairing and sign-in in the Agent app, against the local stack, passing the device check on the Samsung (Android 10). Capture now runs only while the phone is paired;
- Task 7.5: the automatic checks on GitHub, and one CodeRabbit review per pull request.

**Not built yet:** storing transactions and skeletons on the phone and
uploading them (Task 8), the Owner app's screens and its sign-in, float and calculated cash, sending
alerts, reports, a hosted database, and testing on Android 13+ (Task 4b).

---

## 13. Rules that hold everywhere

- **Money is whole cents** (an integer). USD 1,040.00 is `104000`.
- **No real data** in the repository. Real samples stay in git-ignored
  `private/` folders.
- **Customer names and numbers are never stored or uploaded.**
- **No message text in logs or on disk.**
