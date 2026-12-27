# FloatWatch system map

A plain-English map of the system: what each part is, where it lives and how
data moves through it. Keep it current: update it in any task that changes
the structure.

Last updated: Task 4.5 (deleted-message check), December 2026.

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
├── mobile/                          Flutter pub workspace (root pubspec lists the three members)
│   ├── agent_app/                   Agent app: runs on the line's company phone (Android only)
│   │   ├── lib/                     Dart: the app start, the capture entry point and the debug screen (see section 6)
│   │   ├── test/                    Dart: debug screen tests
│   │   └── android/app/src/
│   │       ├── main/kotlin/…/agent/ Kotlin: SMS receiver, capture job, inbox reader, saved state, deleted-message check (see section 6)
│   │       └── test/kotlin/…/agent/ Kotlin unit tests, run on the computer (the arrival matcher and ledger)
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
│           ├── fixtures/            EcoCash test samples (see section 7)
│           ├── masking/             masking tests
│           ├── parsing/             parser tests
│           ├── support/             test helpers (fixture loader, safe labels)
│           └── *_test.dart          checks on the fixtures, and the version test
├── backend/supabase/                Supabase project: config.jsonc; migrations and tests come in Task 5
├── docs/                            plain-English docs, including this map
└── notes/                           owner's notes (git-ignored)
```

---

## 3. The parts

| Part | What it is | Today | Later |
| --- | --- | --- | --- |
| `agent_app` | Flutter + Kotlin app, id `tech.ibantu.floatwatch.agent`, Android only | wakes on an EcoCash SMS and on app start, reads new EcoCash messages from the phone's inbox, parses them and keeps counts only, shown on a debug screen (Task 4); flags an EcoCash message deleted before it was read (Task 4.5) | stores the parsed numbers and skeletons, queues them for upload, real consent screen and pairing |
| `owner_app` | Flutter app, id `tech.ibantu.floatwatch.owner`, Android and iOS | starter app showing the core version | each line's float, calculated cash, alerts, red flags, reconciliation, reports |
| `floatwatch_core` | Shared package for both apps: parser, models, masking | inbox batch processing (Task 4); masking function (Task 3); EcoCash parser and its result model (Task 2); test fixtures and their checks (Task 1) | — |
| `backend/supabase` | Supabase: Postgres, auth, row-level security, Edge Functions, scheduled jobs | local stack runs (CLI 3.6.0, ports 544xx) | tables and row-level security (Task 5); push alerts through Firebase Cloud Messaging (Phase 3) |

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
code path.

How a message goes through:

1. **Wake-up.** When an SMS arrives, Android wakes the receiver. It looks only
   at the sender. If the sender is `+263164USD` (or the debug test sender), it
   queues the capture job; otherwise it does nothing and logs nothing.
   Opening the app also queues the job, to catch up on anything missed.
2. **Job.** WorkManager runs one capture job at a time (`ecocash-capture`). A
   job woken by an SMS waits 3 seconds first and looks again up to three
   times, because the Messages app may not have saved the message yet.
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
   (but see the known limits).

**The first run** (on a new install) starts after the largest inbox id and
the latest time already in the inbox, both read together in one query, so
old history is not imported. It then reads on from there like any other
run. If the inbox cannot be read, the first run does not start; it tries
again next time.

| File | What it holds |
| --- | --- |
| `core: lib/src/capture/inbox_batch.dart` | `processInboxBatch`: a batch of inbox messages in, a summary of counts out. Pure Dart |
| `agent_app: lib/capture_entry.dart` | The Dart entry point the job starts; passes each batch to `processInboxBatch` |
| `agent_app: lib/debug_capture_screen.dart` | Debug screen: permission, last run, totals, last reference, the deleted-message check. Refreshes itself when a background job changes |
| `agent_app: lib/main.dart` | Queues a catch-up on app start and shows the debug screen |
| `agent_app: test/arrival_lines_test.dart` | Tests the debug screen's deleted-message lines and its self-refresh, including a change reported during a refresh |
| `SmsWakeReceiver.kt` | The receiver: checks the sender, queues the job, records the arrival time and queues the delayed check |
| `CaptureWorker.kt` | The job: reads the inbox, runs Dart, saves the result, then runs the deleted-message check |
| `InboxReader.kt` | Inbox queries: messages after a position, the newest position, a count, and the ids and times since a moment (for the check) |
| `CaptureStore.kt` | What the app keeps between runs (see below), including the captured rows saved with each batch; the status is read as one snapshot |
| `ArrivalMatcher.kt` | The deleted-message check's decision: read, waiting, pending or deleted for each arrival. Pure Kotlin, numbers only |
| `ArrivalCheckWorker.kt` | Runs the check, after each capture run and 150 s after the latest arrival; retries while anything is left or a check failed |
| `ArrivalLedger.kt` | The check's bookkeeping: arrival ids, the snapshot a check starts from, applying the verdicts and pruning the proof. Pure Kotlin, numbers only |
| `ArrivalMatcherTest.kt` | 22 unit tests for the matcher (`.\gradlew.bat testDebugUnitTest` in `agent_app\android`). On a fresh clone, run `flutter build apk --debug` in `agent_app` once first: Flutter writes the git-ignored Gradle wrapper and `local.properties` |
| `ArrivalLedgerTest.kt` | 18 unit tests for the bookkeeping, including the clock moving back, the clock moving forward, a long pause before judging, a capture run in progress, a deferred arrival's proof after the clock moved back, and a deferred arrival whose message was not read |
| `SenderRules.kt` | The accepted senders |
| `MainActivity.kt` | The SMS permission request, the debug screen's status, and `statusChanged` when a background job changes |

**Kept on the phone** (app-private storage, not backed up): the position
(the largest inbox id and the latest time processed, kept separately),
totals by type, the last
reference, and the last run's time, trigger, count and error code. For the
deleted-message check: up to 500 arrivals still waiting to be judged (an id
and a time each) and the next arrival id, the captured rows (inbox id and
inbox time) not yet used to close an arrival, kept while within 60 seconds
of an arrival still to judge or less than 2 minutes old, the count of
messages deleted before reading, the arrival time of the last one, and how
many arrivals were dropped because the list was full. **Never kept:**
message text, names, numbers or amounts.

**Logs** hold only counts, inbox ids, triggers, times and error codes.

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
- A message already in the inbox when the first run sets its start counts
  as old history, even the one that woke it. Setting the start at consent
  or pairing is for the planner.
- A message with a reused inbox id is caught by its time only. It can still
  be missed if the phone's clock was moved back, or if a message just read
  is deleted and its id reused within the same millisecond; the
  deleted-message check then counts it as deleted before reading, which at
  least shows the message was missed.
- An unknown message is counted, but its skeleton is not kept yet.
- Tested on Android 10 only (the Samsung); Android 13+ is Task 4b.

### The deleted-message check

Finds an EcoCash message that arrived but was deleted before FloatWatch could
read it, and shows it on the debug screen with its arrival time.

1. **Arrival.** When the receiver accepts an SMS, it records the arrival:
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
  app was force-stopped, and was captured at the next app start) can stand
  in for a deleted one within 60 seconds. That misses a flag; it never raises
  a false one.
- An SMS that arrives before the first capture run has set its start counts
  as old history and is never read, so its arrival is counted as deleted
  before reading. This can happen only just after SMS access is first given.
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
- Arrivals saved by the build before arrival ids have no id. They are read
  with id 0 and judged by the first check; a one-time change of the stored
  format.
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

## 7. Test data (fixtures) and tests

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

## 8. How data flows

1. EcoCash sends an SMS to the line's company phone. *(EcoCash)*
2. Android wakes the Agent app, which reads only messages from `+263164USD` from the inbox (see section 6). *(built in Task 4)*
3. The parser in `floatwatch_core` turns the text into numbers, then the text, customer names and customer numbers are thrown away. *(parser built in Task 2; connected to the Agent app in Task 4, which keeps counts only)*
   For a message the parser does not recognise, the app also keeps a masked skeleton. *(function built in Task 3; not connected yet)*
4. The parsed numbers wait in a queue on the phone, then upload to Supabase; each transaction reference is stored only once. *(Task 5)*
5. Supabase keeps each owner's lines separate (row-level security) and works out float and calculated cash. *(Task 5 and later)*
6. The Owner app shows float, calculated cash, alerts and reconciliation against the worker's blind closing count. *(later)*

Float is read from the balance in each SMS. Cash is calculated, never typed
by the worker.

---

## 9. Status today

**Built:**

- environment: Flutter workspace, both starter apps, `floatwatch_core`, and the local Supabase stack;
- Task 1: fixture format, invented public samples for all seven known types plus unknowns and one sequence, fixture checks, and the masking guide;
- Task 2: the EcoCash parser, tested against every fixture;
- Task 3: masked skeletons, and the narrower rule for an unknown message's balance;
- Task 4: SMS wake-up and inbox capture in the Agent app, passing all nine device tests on the Samsung (Android 10). The app uses the parser; the masking is not connected yet;
- Task 4.5: the deleted-message check and the debug screen's self-refresh, passing the device tests on the Samsung (Android 10).

**Not built yet:** storing transactions and skeletons on the phone, upload,
tables, alerts and reports, and testing on Android 13+ (Task 4b).

---

## 10. Rules that hold everywhere

- **Money is whole cents** (an integer). USD 1,040.00 is `104000`.
- **No real data** in the repository. Real samples stay in git-ignored
  `private/` folders.
- **Customer names and numbers are never stored or uploaded.**
- **No message text in logs or on disk.**
