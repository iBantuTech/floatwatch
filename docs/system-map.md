# FloatWatch system map

A plain-English map of the system: what each part is, where it lives and how
data moves through it. Keep it current: update it in any task that changes
the structure.

Last updated: Task 1 (sample fixtures), December 2026.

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
│       ├── lib/                     package code (today only coreVersion(); the parser comes in Task 2)
│       └── test/
│           ├── fixtures/            EcoCash test samples (see section 4)
│           ├── support/             test helpers (fixture loader)
│           └── *_test.dart          tests
├── backend/supabase/                Supabase project: config.jsonc; migrations and tests come in Task 5
├── docs/                            plain-English docs, including this map
└── notes/                           owner's notes (git-ignored)
```

---

## 3. The parts

| Part | What it is | Today | Later |
| --- | --- | --- | --- |
| `agent_app` | Flutter + Kotlin app, id `tech.ibantu.floatwatch.agent`, Android only | starter app showing the core version | wakes on each SMS, keeps only EcoCash messages, parses them, queues the numbers for upload (Tasks 2–4) |
| `owner_app` | Flutter app, id `tech.ibantu.floatwatch.owner`, Android and iOS | starter app showing the core version | each line's float, calculated cash, alerts, red flags, reconciliation, reports |
| `floatwatch_core` | Shared package for both apps: parser, models, masking | version string only; test fixtures and their checks (Task 1) | EcoCash parser (Task 2), masking function (Task 3) |
| `backend/supabase` | Supabase: Postgres, auth, row-level security, Edge Functions, scheduled jobs | local stack runs (CLI 3.6.0, ports 544xx) | tables and row-level security (Task 5); push alerts through Firebase Cloud Messaging (Phase 3) |

`floatwatch_core` is a Flutter package for now (tests run with
`flutter test`). Parser code in its `lib/` must have no Flutter imports, so it
can become pure Dart later without changes.

---

## 4. Test data (fixtures)

All under `mobile/packages/core/test/`:

| Path | What it holds |
| --- | --- |
| `fixtures/README.md` | Fixture format and the guide for masking real samples |
| `fixtures/ecocash_usd/public/` | Invented samples, committed: one file per message type, plus `unknown.json` and `sequence_01.json` (one invented trading day whose balances add up) |
| `fixtures/ecocash_usd/private/` | The owner's masked real samples. Git-ignored, on the owner's machine only; the private tests are skipped when it is absent |
| `support/fixture_loader.dart` | Finds and decodes fixture files; the parser tests (Task 2) will reuse it |
| `fixtures_check_test.dart` | Checks the fixtures themselves: format, unique ids, references, that the text matches the expected values, the privacy guard on numbers, and sequence arithmetic |

Each fixture pairs an SMS text with the result the parser must produce.
Public fixtures use only the reserved fake ranges: customer numbers
`700000000`–`700000999`, agent codes `099900`–`099999`.

---

## 5. How data flows

1. EcoCash sends an SMS to the line's company phone. *(EcoCash)*
2. Android wakes the Agent app, which keeps only messages from `+263164USD`. *(Task 4)*
3. The parser in `floatwatch_core` turns the text into numbers, then the text, customer names and customer numbers are thrown away. *(Tasks 2 and 3)*
4. The parsed numbers wait in a queue on the phone, then upload to Supabase; each transaction reference is stored only once. *(Task 5)*
5. Supabase keeps each owner's lines separate (row-level security) and works out float and calculated cash. *(Task 5 and later)*
6. The Owner app shows float, calculated cash, alerts and reconciliation against the worker's blind closing count. *(later)*

Float is read from the balance in each SMS. Cash is calculated, never typed
by the worker.

---

## 6. Status today

**Built:**

- environment: Flutter workspace, both starter apps, `floatwatch_core`, and the local Supabase stack;
- Task 1: fixture format, invented public samples for all seven known types plus unknowns and one sequence, fixture checks, and the masking guide.

**Not built yet:** the parser, masking, SMS receiver, tables, alerts and
reports.

---

## 7. Rules that hold everywhere

- **Money is whole cents** (an integer). USD 1,040.00 is `104000`.
- **No real data** in the repository. Real samples stay in git-ignored
  `private/` folders.
- **Customer names and numbers are never stored or uploaded.**
