# EcoCash test fixtures

This folder holds the EcoCash SMS samples the parser is tested against, and
the expected result for each. The checks in `test/fixtures_check_test.dart`
keep them correct and safe.

```
test/fixtures/
├── README.md              this guide
└── ecocash_usd/
    ├── public/            invented samples, committed to the repository
    └── private/           your masked real samples, git-ignored, never committed
```

- **`public/`** holds invented data only. Anyone can read it, because the
  repository is public.
- **`private/`** holds your masked real samples. It is ignored by git
  (`**/private/` in the root `.gitignore`). It exists only on your machine.
  When it is absent, the private tests are skipped and the run still passes.

Run the checks from the package folder (from the repository root:
`cd mobile/packages/core`):

```
cd mobile/packages/core
flutter test
```

---

## 1. Fixture format

### Per-type file

Each per-type file (for example `cash_in_present.json`) is a JSON array of
fixtures. One fixture looks like this:

```json
{
  "id": "cash_in_present_01",
  "note": "plain case",
  "sender": "+263164USD",
  "sms": "USD 30.00 Cash-In sent to TAFADZWA MOYO. COMM: USD 0.12. TXN ID:CI261118.1849.T1000001. New balance: USD 827.00",
  "expect": {
    "type": "cash_in_present",
    "currency": "USD",
    "amount_cents": 3000,
    "net_sent_cents": null,
    "balance_cents": 82700,
    "commission_cents": 12,
    "reference": "CI261118.1849.T1000001",
    "counterparty": "customer",
    "counterparty_agent_code": null
  }
}
```

| Field | Meaning |
| --- | --- |
| `id` | Unique across all fixture files, public and private: `<type>_<two digits>` |
| `note` | What this sample tests, for example "line break inside" |
| `sender` | Always `+263164USD` for now |
| `sms` | The full message, exactly as EcoCash sends it; `\n` for a line break |
| `type` | One of `cash_in_present`, `cash_in_remote`, `cash_out_local`, `cash_out_diaspora`, `agent_transfer_received`, `agent_transfer_sent`, `commission_payout`, `unknown` |
| `currency` | `USD`, or `null` for unknown |
| `amount_cents` | The amount that moves the float, in whole cents |
| `net_sent_cents` | Remote cash-in only: the `Sent` amount the recipient receives; otherwise `null` |
| `balance_cents` | The new balance; `null` when the message has none (commission payout) |
| `commission_cents` | Present cash-in only, when the message states `COMM`; otherwise `null` |
| `reference` | The full reference, for example `CI261118.1849.T1000001`; `null` for unknown |
| `counterparty` | `customer`, `agent` or `none`; `null` for unknown |
| `counterparty_agent_code` | Agent transfers only: the 6-digit code as text (keeps the leading 0); otherwise `null` |

For `unknown`, `type` is `"unknown"` and every other field is `null` except
`balance_cents`, which is set when the message shows one readable USD figure
labelled `New balance` or `New wallet balance` (any case). Two different
figures give `null`.

**Money is always whole cents.** USD 1,040.00 is `104000`. USD 0.12 is `12`.
There are no decimals, so there are no rounding errors.

**A remote cash-in moves the float by `Amount`, not `Sent`.** The worker
collects the full Amount in cash.

### Sequence file

A sequence file (name starting `sequence_`) is one object: a run of
fixtures in time order, whose balances must add up.

```json
{
  "id": "sequence_01",
  "note": "one invented trading day",
  "opening_balance_cents": 50000,
  "fixtures": [ ... ]
}
```

Starting from `opening_balance_cents`:

- cash-ins (present and remote) and agent transfers sent **subtract** the
  amount;
- cash-outs (local and Diaspora), agent transfers received and commission
  payouts **add** it.

Every `balance_cents` that is set must equal the running balance exactly,
and the running balance must never go below zero. Fixtures must be in time
order (by the date and time in their references). A sequence must include
at least one of each of the seven known types. `unknown` fixtures cannot be
in a sequence.

### Id numbering

| Where | Numbers |
| --- | --- |
| Public per-type files | `01` to `49` |
| Public sequences | `51` to `69` |
| Private fixtures | `70` to `99` |

Ids have two digits, so each type can have at most 99 fixtures in all.

### Message templates

The seven known wordings. The parts in `{ }` change from message to message;
everything else is EcoCash's fixed wording.

`cash_in_present`

```
USD {amount} Cash-In sent to {NAME}. COMM: USD {comm}. TXN ID:CI{ref}. New balance: USD {balance}
```

`cash_in_remote`

```
Send Money to other Confirmation: Amount: USD {amount}. Sent: USD {net} to {CUSTOMER NO} - {Name}. Approval Code: CI{ref}. New balance: USD {balance}.
```

`cash_out_local`

```
Ecocash CashOut Confirmation: USD {amount} transfered from {CUSTOMER NO} - {NAME} was successful. Txn ID: CO{ref}. New wallet balance: USD {balance}.
```

`cash_out_diaspora`

```
USD {amount} Diaspora Funds cash-out from {CUSTOMER NO} - {NAME} is successful. Txn ID: CO{ref}. New wallet balance: USD {balance}.
```

`agent_transfer_received`

```
EcoCash: Transfer Confirmation. USD {amount} from {AGENT CODE} - {NAME}. Approval Code: PP{ref}. New Wallet Balance: USD {balance}.
```

`agent_transfer_sent`

```
USD {amount} was sent to {AGENT CODE} - {NAME}. Approval Code: PP{ref} New Wallet Balance:  USD {balance}
```

`commission_payout`

```
Commission disbursement is successful from your Commission wallet to MMONEY wallet for an Amount of USD {amount} and Txn ID. CP{ref}.
```

What the parts in `{ }` hold:

- `{ref}` is `{YYMMDD}.{HHMM}.T{7 digits}`, after the 2-letter prefix shown
  in each template (`CI`, `CO`, `PP`, `CP`).
- `{CUSTOMER NO}` is 9 digits starting with 7.
- `{AGENT CODE}` is 6 digits and can start with 0.
- `{NAME}` was in capitals in the real samples, `{Name}` in mixed case.
- Amounts may carry a thousands separator (`1,040.00`).
- Whether real messages contain line breaks is unknown; the parser treats
  them as spaces.

Keep these quirks when you write a fixture:

- `transfered` is EcoCash's own spelling;
- `cash_in_present` has no space after `TXN ID:`;
- `agent_transfer_sent` has no full stop after the reference, and two spaces
  after `Balance:`.

The parser reads any run of spaces or line breaks as one space, and the final
full stop is optional.

---

## 2. Rules for public data

Everything in `public/` is **invented**:

- customer numbers: only `700000000` to `700000999` (9 digits, starting with 7);
- agent codes: only `099900` to `099999`;
- names: invented, in capitals or mixed case;
- amounts, balances and references: invented, with `T` numbers from
  `T1000001` upward.

Never put a real or masked-real message in `public/`.

---

## 3. Turning a real SMS into a private fixture

Do this on your own machine only. Never paste a real message into a chat,
an issue, a commit message or any file outside `private/`.

1. **Create the folder** if it does not exist:
   `mobile/packages/core/test/fixtures/ecocash_usd/private/`
2. **Copy the message** into a new fixture in a `.json` file in that folder.
   Any file name works, for example `cash_in_present.json`. Do not start the
   name with `sequence_`. File names appear in test output, so never put a
   real name, number or reference in a file name.
3. **Replace every name** with an invented name. Keep the capitals or mixed
   case it had.
4. **Replace every customer number** with one in `700000000` to `700000999`.
5. **Replace every agent code** with one in `099900` to `099999`.
6. **Replace the 7 digits after `T`** in the reference with invented digits.
   Keep the prefix, date and time (`CI261118.1849.T` stays).
7. **Keep the amounts and balances.** They stay in the git-ignored folder.
8. **Keep EcoCash's wording exactly**: spelling (`transfered`), capitals,
   spacing (two spaces in `Balance:  USD`), punctuation and line breaks
   (write a line break as `\n`).
9. **Fill in `expect`** as in section 1. Use the masked reference, not the
   real one.
10. **Give it an id** from `70` to `99`, for example `cash_out_local_70`.

### Worked example (all values invented)

Before masking, a cash-out reads like this, with real details in the marked
places:

```
Ecocash CashOut Confirmation: USD 50.00 transfered from <real customer number> - <REAL NAME> was successful. Txn ID: CO261118.0905.T<real 7 digits>. New wallet balance: USD 877.00.
```

After masking:

```
Ecocash CashOut Confirmation: USD 50.00 transfered from 700000870 - FARAI CHIPO was successful. Txn ID: CO261118.0905.T7000870. New wallet balance: USD 877.00.
```

---

## 4. Checking your work

Run `flutter test` from the package folder. When `private/` exists, the
private fixtures get these checks:

| Check | What it catches |
| --- | --- |
| 1 | A file that is not valid JSON, a missing or extra field, a wrong type |
| 2 | An id used twice, across public and private |
| 4 | A sender other than `+263164USD` |
| 5 | A reference with the wrong shape, or a prefix that disagrees with the type |
| 6 | A reference, amount, balance or agent code in `expect` that is not in the message |
| 7 | **Privacy guard**: any 9-digit number outside `700000000`–`700000999`, any 6-digit number outside `099900`–`099999`, or any other number of 7 or more digits |

If check 7 fails, a real-looking number slipped through. The failure names
the file, position and id, but **never shows the number or the message**.
Open the file and fix it.

No failure prints text from inside a fixture. Unexpected field names are
only counted, and an id is shown only when it is one of the known types
followed by two digits (for example `cash_out_local_70`).

### What the checks cannot catch

- **Real names.** No test can tell a real name from an invented one. Read
  every name yourself.
- **Real `T` digits.** A real reference number looks the same as an invented
  one. Replace them every time.
- **Anything you paste elsewhere.** The checks only read these files.

### Before every commit

Run `git status`. Nothing under `private/` should ever be listed. If it is,
stop and do not commit.
