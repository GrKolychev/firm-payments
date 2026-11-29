# Phase 1 Quickstart: Validating Bulk Firm Payments

**Date**: 2026-11-29 | **Plan**: [plan.md](./plan.md) | **Contract**:
[contracts/openapi.yaml](./contracts/openapi.yaml) | **Data model**: [data-model.md](./data-model.md)

This is a validation and run guide: how to bring the service up and what to execute to establish
that it does what the specification says. It contains no implementation code — that belongs to
`tasks.md` and the implementation phase.

Under Principle I nothing here is evidence until it has been executed and has passed in the session
that claims it. A scenario that is described below but not run proves nothing.

---

## Prerequisites

- Docker, and an editor or CLI that opens a devcontainer.
- Nothing installed on the host. Ruby, Rails, the suite and PostgreSQL all run inside the
  container; the suite is never run against a host Ruby or a host database.

## Setup

Open the repository in the devcontainer, then from the application container:

```bash
bin/setup                  # bundle install, create and migrate the development and test databases
bin/rails db:seed          # the three firms of docs/challenge.md
```

### Confirm the environment is the one the plan names

Do this first and read the output. The plan names Ruby 4.0.10, Rails 8.1.4.1 and PostgreSQL 18, and
Principle VI does not accept a version taken on trust:

```bash
ruby -v
bin/rails runner 'puts Rails.version'
bin/rails runner 'puts ActiveRecord::Base.connection.select_value("SELECT version()")'
```

### Confirm the request path has no parser above it

The guarantee that no caller input can produce a `500` rests on there being no body parser and no
decompressor above the application. Look at the real stack, not at the configuration meant to
produce it:

```bash
bin/rails middleware
bin/rails runner 'p ActionDispatch::Request.parameter_parsers'   # expect {}
```

## Run the service

```bash
bin/rails server -b 0.0.0.0
```

---

## Executing the suite

```bash
bundle exec rspec                      # everything
bundle exec rspec spec/unit            # amounts, validation, outcome classification — no database
bundle exec rspec spec/requests        # the transport path end to end
bundle exec rspec spec/hostile         # the FR-009c corpus
bundle exec rspec spec/integration     # PostgreSQL-backed atomicity
bundle exec rspec spec/concurrency     # PostgreSQL-backed locking and money conservation
```

The full suite — units and PostgreSQL-backed specs together — must pass before any commit. A
skipped, pending or quarantined example is not a pass; its subject is not done.

---

## Validation scenarios

Each scenario below is an executable proof of one user story. The acceptance criteria are stated in
[spec.md](./spec.md) and the statuses and bodies in
[contracts/openapi.yaml](./contracts/openapi.yaml); they are not repeated here.

### 1. The challenge's sample request is applied exactly (US1, SC-002)

**Suite**: `spec/integration`

Seed the three firms, submit the sample request from `docs/challenge.md`, and assert `201`, the
three resulting balances to the cent, and three payment rows with the right payer, payee, amount in
cents and description. Then assert that the three rows share one `batch_id`.

**Expected**: `201`. Pinecrest 3,674,875 cents, Lopez 170,075, Nair 1,405,050. The amounts recorded
for `"6250"` and `"5800.5"` are 625,000 and 580,050 — the proof that conversion is exact.

### 2. No float touches money (Principle IV, SC-006)

**Suite**: `spec/unit`

Convert `"1200.75"` and `"0.10"` — values with no exact binary representation — and assert 120,075
and 10. Assert that `"1.005"`, `"0"`, `"-5.00"`, `"1,200.75"`, `""` and a JSON number are all
refused rather than adjusted.

**Expected**: exact cents for the first two; `400` for every member of the second group.

### 3. An unaffordable request changes nothing (US2, SC-004)

**Suite**: `spec/integration`

Seed a payer below the request total, submit, assert `422` with an empty body. Then compare every
balance and the whole `payments` table against a snapshot taken before the request.

**Expected**: `422`, and the database indistinguishable from its prior state — including for a
request where the payer could afford the first payment but not all of them. Not even the affordable
one exists.

### 4. Concurrent requests never overdraw and never deadlock (US3, FR-016c, SC-003, SC-005)

**Suite**: `spec/concurrency` — transactional fixtures off, real threads, independent connections,
truncation between examples. A shared wrapping transaction would defeat the point and the test would
prove nothing.

Four scenarios, each run enough times to be meaningful rather than once:

1. **Shared payer.** A payer that can afford either of two requests but not both; fire both.
   Expect exactly one `201`, one `422`, and a final balance of zero — never negative.
2. **Mutual payment.** A pays B while B pays A, both affordable, fired together. Expect two `201`s,
   no deadlock error reaching either caller, and each balance equal to its start minus what it paid
   plus what it received.
3. **Mutual payment, one affordable.** The same shape with only one payer funded. Expect one `201`,
   one `422`, no deadlock, no negative balance.
4. **Reverse-order overlap.** Two payers whose payee lists overlap in opposite orders. Expect both
   answered, neither with a deadlock, and each payee holding the sum of its credits.

**Expected**: no deadlock error in any run; no negative balance in any run; the sum of all balances
after equals the sum before. Scenarios 2 and 4 are the only evidence that the ordered
`SELECT … FOR UPDATE` acquires locks in the order the design assumes — that claim may not be argued
from the SQL.

### 5. No caller input produces a 500 (US4 scenario 29, FR-009c, SC-010)

**Suite**: `spec/hostile`

Drive the whole corpus through the real endpoint and assert, for every member, that the response is
not `500` and that it carries a correlation id. The corpus must include at minimum:

- an empty body;
- a truncated JSON document;
- invalid UTF-8 byte sequences;
- a deeply nested structure;
- a number too large to represent;
- a body exceeding 4 MiB;
- the wrong value type in each field of the request, one at a time;
- a JSON root that is an array, and one that is a bare string;
- trailing data after the document;
- an object carrying `"amount"` twice;
- a gzip `Content-Encoding` body, to confirm nothing above the application expands it.

**Expected**: every response a deliberately chosen status — `400`, `413`, `415` or `422`. No `500`.
This is a property of the whole request path including the framework, so it may not be argued from
the validation code.

### 5a. Every JSON edge case produces its stated status (FR-009g, SC-010a)

**Suite**: `spec/hostile` — a table-driven suite, one example per enumerated case

Scenario 5 asserts only that nothing is a `500`. This one asserts the *exact* status of every JSON
edge case FR-009g enumerates, which is a stronger and separate claim. Take the enumeration from
FR-009g rather than from this file, and execute every member against the running endpoint.

The grouping there is: bodies that are not readable documents → `400`; a field the contract does not
define → `400`; and a set that **must be accepted**. That last group is the point of the scenario —
a test suite that only refuses things would pass with a validator that refuses everything.

**Expected**: each case the status FR-009g states. Two cases are the ones most likely to be
implemented wrongly, so check them deliberately:

- **A raw, unescaped newline inside a JSON string is `400`** — invalid JSON — *even though* a
  newline is legitimate description content. A multi-line description arrives as an escaped `\n`
  and is accepted, stored with the newline intact. These two cases sit side by side in the suite.
- **500 surrogate escape pairs is a 500-code-point description and must be accepted**, at 2,000
  bytes. Counting UTF-16 units would reject it; counting bytes would reject it four times over.

### 5b. Letter case in an identifier never changes an outcome (FR-001a, SC-010b)

**Suite**: `spec/integration` for the lookup and the folding, `spec/unit` for the self-payment check

Four assertions:

1. Seed a firm, then submit a request naming it as payer with the identifier upper-cased. It is
   found, and the request is decided on its real balance — not denied as an unknown firm.
2. Submit a request whose payer and one payee are the same UUID in different cases. The whole
   request is denied as a self-payment, before the transaction opens.
3. Submit an accepted request naming one payee twice in different cases. Assert the firm's row was
   locked once, it was credited the sum of both payments, and two separate payment rows exist.
4. Attempt to insert two firms whose identifiers differ only in case. The database refuses it.

**Expected**: identical outcomes for a request and its upper-cased twin, and a database that cannot
hold two firms sharing one public identity. Assertion 4 is the one that fails loudly if the unique
index was written `UNIQUE (uuid)` instead of on `lower(uuid)`.

### 6. Every refusal returns the status the contract names (US4)

**Suite**: `spec/requests`

Work through the transport and contract cases in turn: unknown path → `404`; `GET` or `PUT` on the
endpoint → `405` with `Allow: POST`; missing or `text/plain` content type → `415`; body over 4 MiB →
`413`, asserting the body was not read to its end; 1,001 payments → `400`, and exactly 1,000 →
processed; `"21474836.48"` → `400` with no balance read; a 501-character description → `400`, and
exactly 500 → stored; 500 non-ASCII characters → accepted, proving the limit counts characters;
`""` and `"   "` → `400`, as is a description of only newlines and tabs, which is whitespace-only;
`\u0000` or U+FFFD in a description → `400`, never accepted with the character removed; an escaped
newline or tab in a description → **accepted** and stored intact; an accepted description with
surrounding spaces → read back with those spaces intact.

Then the two cases the operator's 400/422 line moved (research.md §4a), which are the ones most
likely to be written from the stale spec wording: a field the contract does not define, at the top
level and inside a payment → `400` with `error: unknown_field` and the field's path, **not** a bare
`422`; an empty `payments` list → `400` with `error: empty_payments`, **not** `422`.

**Expected**: each status as the contract states, and nothing persisted for any refusal.

### 7. Business-rule denials are indistinguishable (FR-011, SC-008)

**Suite**: `spec/requests`

Produce a denial from each of the five business-rule reasons — insufficient funds, unknown payer,
unknown payee, self-payment, payee at the storage ceiling — and compare the responses to each other
byte for byte, headers included, allowing only the correlation id to differ.

Separately: for a self-payment denial, the one business rule that needs no stored data, assert that
no row was locked and no connection was used for a stored-data read.

**Expected**: identical `422` responses with empty bodies. And for every denial, exactly one log
entry naming the reason, carrying the correlation id, with that reason's counter advanced — the only
place the reason appears.

### 8. A 400 tells the caller what to fix (FR-009a, SC-011)

**Suite**: `spec/requests`

For each `400` cause, assert the body carries an error code, the failing field's path, and the rule
— and assert the submitted value is **not** echoed back. `unknown_field` and `empty_payments` are
part of this set now, so a caller sending `"currency": "EUR"` learns which field was not recognised
rather than receiving a bare status.

**Expected**: a body matching `BadRequest` in the contract, with `field` reading, for example,
`payments[3].amount`.

### 9. Correlation ids behave (FR-019, FR-019a)

**Suite**: `spec/requests`

Submit with `X-Request-ID: abc-123` and assert the id is echoed on each of `201`, `400`, `422`,
`500` and `503`, and appears on the log lines for the request. Submit a 200-character id, and one
containing a newline; assert a generated id is echoed instead and that no log line was split.
Submit with no header; assert a generated id is echoed.

**Expected**: the caller's id when acceptable, a generated one otherwise, present on every response
without exception.

### 10. An indeterminate outcome is reported as indeterminate (US5, SC-007, SC-007a)

**Suite**: `spec/integration`, with fault injection

Force a failure at commit time with an ambiguous error. Assert `500`, the correlation id on the
response, an indeterminate-outcome log entry carrying that id, and the dedicated counter advanced.
Assert the marker was recorded with no database write — then repeat with the database entirely
unreachable and assert recording still succeeds.

Separately, force a failure that definitely wrote nothing — no connection obtainable, or a definite
rollback — and assert `503` with a log line saying a retry is safe.

Finally, inspect the database after an indeterminate outcome: either every payment row of that
request is present or none is, and the rows present are found together by their shared `batch_id`.

**Expected**: `500` for the ambiguous case, `503` for the established-safe case, and never `201` or
`422` for either.

### 11. The admissible total cannot overflow (FR-004c)

**Suite**: `spec/unit`

Assert by execution that 1,000 × 2,147,483,647 is 2,147,483,647,000 and that it is below the 64-bit
maximum. FR-004c requires this asserted rather than inferred from the arithmetic.

### 12. A payee at the storage ceiling is denied, not overflowed (FR-013a)

**Suite**: `spec/integration`

Seed a payee one cent below the 64-bit maximum and submit a request crediting it two cents.

**Expected**: `422`, the reason logged as a storage-ceiling denial, nothing persisted, and **no
database error** — a foreseeable condition must not reach the caller as an unknown outcome.

---

## A manual look, for the avoidance of doubt

Useful while developing; it is not evidence of anything.

```bash
curl -i -X POST http://localhost:3000/bulk_payments \
  -H 'Content-Type: application/json' \
  -H 'X-Request-ID: local-check-1' \
  --data-binary @- <<'JSON'
{
  "payer_firm_uuid": "3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41",
  "payments": [
    { "amount": "6250",    "payee_firm_uuid": "e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25", "description": "Overflow returns, August 2026" },
    { "amount": "5800.5",  "payee_firm_uuid": "e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25", "description": "Amended returns, August 2026" },
    { "amount": "1200.75", "payee_firm_uuid": "8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10", "description": "Bookkeeping cleanup, 3 clients" }
  ]
}
JSON
```

Expect `201 Created`, an empty body, and `X-Request-ID: local-check-1`. Then:

```bash
bin/rails runner 'puts ActiveRecord::Base.connection.select_all("SELECT name, balance_cents FROM firms ORDER BY id").to_a.inspect'
```

Expect 3,674,875 / 170,075 / 1,405,050.

A `curl` that looks right is not a passing test. Only `bundle exec rspec` is.

---

## Done when

- `bundle exec rspec` passes in full, inside the devcontainer, with nothing skipped or pending.
- All fourteen scenarios above have been executed, not merely written.
- Every case enumerated in FR-009g has a corresponding example that ran and passed. FR-009g states
  that a case described but not executed does not satisfy it.
- The four execution obligations in the Constitution Check of [plan.md](./plan.md) have each been
  discharged by a test that ran before the code depending on it was written: the FR-009g JSON
  corpus, PostgreSQL lock-acquisition order, the absence of a parser or decompressor in the
  assembled middleware stack, and case-insensitive identifier handling end to end.
- No log line anywhere contains a description (FR-002d), asserted rather than reviewed.
- The README documents what FR-020 requires: the added `batch_id` column, the widening of both
  money columns to 64-bit, that an unknown outcome is resolved by reconciling `batch_id` against
  the payer's balance rather than by retrying, and the per-payment and per-request limits as
  caller-observable constraints.
