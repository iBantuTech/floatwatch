# FloatWatch system map

A plain-English map of the system: what each part is, where it lives and how
data moves through it. Keep it current: update it in any task that changes
the structure.

Last updated: Task 3 (masking), December 2026.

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
│   ├── owner_app/                   Owner app: for line owners (Android and iOS)
│   └── packages/core/               floatwatch_core: shared code used by both apps
│       ├── lib/
│       │   ├── floatwatch_core.dart what the apps import: coreVersion(), the parser and maskSkeleton()
│       │   └── src/
│       │       ├── masking/         masked skeletons (see section 5)
│       │       └── parsing/         the SMS parser (see section 4)
│       │           └── ecocash/     the EcoCash provider
│       └── test/
│           ├── fixtures/            EcoCash test samples (see section 6)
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
| `agent_app` | Flutter + Kotlin app, id `tech.ibantu.floatwatch.agent`, Android only | starter app showing the core version | wakes on each SMS, keeps only EcoCash messages, parses them, queues the numbers for upload (from Task 4) |
| `owner_app` | Flutter app, id `tech.ibantu.floatwatch.owner`, Android and iOS | starter app showing the core version | each line's float, calculated cash, alerts, red flags, reconciliation, reports |
| `floatwatch_core` | Shared package for both apps: parser, models, masking | masking function (Task 3); EcoCash parser and its result model (Task 2); test fixtures and their checks (Task 1) | — |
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

## 6. Test data (fixtures) and tests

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

Each fixture pairs an SMS text with the result the parser must produce.
Public fixtures use only the reserved fake ranges: customer numbers
`700000000`–`700000999`, agent codes `099900`–`099999`.

---

## 7. How data flows

1. EcoCash sends an SMS to the line's company phone. *(EcoCash)*
2. Android wakes the Agent app, which keeps only messages from `+263164USD`. *(Task 4)*
3. The parser in `floatwatch_core` turns the text into numbers, then the text, customer names and customer numbers are thrown away. *(parser built in Task 2; connected to the Agent app in Task 4)*
   For a message the parser does not recognise, the app also keeps a masked skeleton. *(function built in Task 3; not connected yet)*
4. The parsed numbers wait in a queue on the phone, then upload to Supabase; each transaction reference is stored only once. *(Task 5)*
5. Supabase keeps each owner's lines separate (row-level security) and works out float and calculated cash. *(Task 5 and later)*
6. The Owner app shows float, calculated cash, alerts and reconciliation against the worker's blind closing count. *(later)*

Float is read from the balance in each SMS. Cash is calculated, never typed
by the worker.

---

## 8. Status today

**Built:**

- environment: Flutter workspace, both starter apps, `floatwatch_core`, and the local Supabase stack;
- Task 1: fixture format, invented public samples for all seven known types plus unknowns and one sequence, fixture checks, and the masking guide;
- Task 2: the EcoCash parser, tested against every fixture;
- Task 3: masked skeletons, and the narrower rule for an unknown message's balance. No app uses the parser or the masking yet.

**Not built yet:** SMS receiver, tables, alerts and reports.

---

## 9. Rules that hold everywhere

- **Money is whole cents** (an integer). USD 1,040.00 is `104000`.
- **No real data** in the repository. Real samples stay in git-ignored
  `private/` folders.
- **Customer names and numbers are never stored or uploaded.**
