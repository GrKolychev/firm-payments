# Tasks: Bulk Firm Payments

**Input**: Design documents from `/specs/001-bulk-firm-payments/`

**Prerequisites**: [plan.md](./plan.md), [spec.md](./spec.md), [research.md](./research.md),
[data-model.md](./data-model.md), [contracts/openapi.yaml](./contracts/openapi.yaml),
[quickstart.md](./quickstart.md)

**Tests**: Required, and in strict TDD order. Every test task is immediately followed by the one
implementation task it unlocks. A test task is not complete until its failure has been **observed
by execution and the failure output reported**; only then does the implementing task begin. This is
Principle I of the constitution, not a style preference: a test that was never seen red is not
evidence that the code made it green.

**Organization**: Tasks are grouped by user story. Within a story, test and implementation
alternate — a story's tests are deliberately *not* collected into one block followed by its code.

## Format: `[ID] [P?] [Story] Description`

- **[TEST]**: a failing test to be written and observed red first
- **[P]**: may run in parallel — used sparingly. A task is marked `[P]` only when it touches files
  no other *incomplete* task touches. The RSpec harness, the migrations and everything on the
  transaction path are never `[P]`, so almost nothing qualifies: there are two `[P]` tasks in 97.
- **[Story]**: US1–US5, on user-story phases only

## Path conventions

Single Rails API-only application at the repository root, per the Source Code tree in
[plan.md](./plan.md). Specs live under `spec/{unit,requests,hostile,integration,concurrency}`.

**Note on phase 1.** The instruction was that the devcontainer and the compose file come first, in
that order, before any user story. They are T001 and T002 and nothing precedes them. They sit under
the Setup heading rather than the Foundational one only because nothing in this repository can be
created or run before the container exists — the ordering is the one asked for.

---

## Phase 1: Setup (the container, before anything else)

**Purpose**: the environment the whole feature is built and tested inside. Nothing is ever run
against a host Ruby or a host database (research.md §11).

- [X] T001 Create `.devcontainer/devcontainer.json`: Compose-based devcontainer naming the app
  service, Ruby 4.0.10, forwarded port 3000, and a post-create command that runs `bin/setup`
  (research.md §1, §11)
- [X] T002 Create `.devcontainer/compose.yaml`: an app service and a PostgreSQL 18 service with a
  named volume, exposing the database to the app service by environment variable only
  (research.md §11)

**Checkpoint**: the container builds and opens, and reaches the database service.

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: the application skeleton, the harness, the schema, and the two cross-cutting concerns
every story's responses depend on — the correlation id, which FR-019 requires on *every* response
without exception, and the log and counters, which FR-011a and FR-018a make a tested output.

**⚠️ No user story work begins until this phase is complete.**

- [X] T003 Generate the Rails 8.1.4.1 application in place at the repository root with
  `rails new . --api --database=postgresql --skip-test`, and delete the generated defaults the
  feature does not use (research.md §1; Principle II)
- [X] T004 Pin the dependency set in `Gemfile` to exactly `rails`, `pg`, `json`, `puma` and
  `rspec-rails` — no HTTP client, no serializer, no validation gem, and **no `sqlite3` entry at
  all**, so that substituting SQLite for PostgreSQL is impossible rather than merely discouraged
  (research.md §3, §11; Principle II)
- [X] T005 Install RSpec into `spec/rails_helper.rb` and `spec/spec_helper.rb`, create
  `spec/{unit,requests,hostile,integration,concurrency}`, and configure transactional fixtures
  **on** by default with a `:concurrency` tag that turns them off and cleans by truncation
  (research.md §11). Never `[P]`: this is the harness every later task runs through
- [X] T006 Configure `config/database.yml` for the development and test databases against the
  compose PostgreSQL service, reading the connection from the environment
- [X] T007 [TEST] Write `spec/integration/lock_timeout_spec.rb` asserting that on the connection
  the application itself checks out, `SHOW lock_timeout` returns `2s` and `SHOW statement_timeout`
  returns `5s` — asserted on that connection and not on a session the example configured for
  itself, because a value set anywhere else proves nothing about the money path. The example needs
  only the connection T006 configures, so it is red here for exactly one reason: the two settings
  are absent (research.md §9, FR-018b). Observe it fail and report the failure output before T008
  begins
- [X] T008 Set `lock_timeout` to 2s and `statement_timeout` to 5s on the application's database
  connection in `config/database.yml`, and record both values in research.md §9 beside the
  `PG::QueryCanceled` row they make reachable — a lock wait that is bounded is what turns an
  indefinite block into an error the classifier can answer `503` to (FR-018b). What those values
  buy — a bounded wait answered `503` through the `PG::QueryCanceled` branch rather than a thread
  parked forever — is asserted by T086, where the endpoint and the classifier exist
- [ ] T009 [TEST] Write `spec/unit/environment_spec.rb` asserting by execution that the running
  Ruby is 4.0.10, `Rails.version` is 8.1.4.1, and `SELECT version()` reports PostgreSQL 18 —
  Principle VI does not accept a version taken on trust (research.md §1, quickstart.md Setup).
  Observe it fail and report the failure output before T010 begins
- [ ] T010 Correct the pins in `.devcontainer/compose.yaml`, `.devcontainer/devcontainer.json` and
  `Gemfile` until T009 is green, and report the three versions the run actually printed
- [ ] T011 [TEST] Write `spec/requests/middleware_stack_spec.rb` asserting against the **real**
  assembled stack (`Rails.application.middleware`) that it contains no body parser and no
  decompressor above the application, and that `ActionDispatch::Request.parameter_parsers` is `{}`
  — execution obligation 3 of plan.md, which may not be argued from configuration intent. Observe
  it fail and report the failure output before T012 begins
- [ ] T012 Configure `config/application.rb`: `config.api_only = true`, set
  `ActionDispatch::Request.parameter_parsers = {}`, and remove any body parser or decompressor from
  the stack (research.md §2)
- [ ] T013 [TEST] Write `spec/integration/firms_schema_spec.rb` asserting that two firms whose
  identifiers differ only in letter case cannot both be inserted, that a negative balance is refused
  by a database constraint, and that the balance column is 64-bit — covering data-model.md
  `firms.uuid`, data-model.md `firms.balance_cents` and data-model.md `firms.name`, and
  quickstart.md scenario 5b assertion 4,
  the one that fails loudly if the index was written `UNIQUE (uuid)`. Observe it fail and report the
  failure output before T014 begins
- [ ] T014 Write the `firms` migration in `db/migrate/` creating data-model.md `firms.id`
  (`bigserial`, which also fixes the global lock order of FR-016a), data-model.md `firms.name`,
  data-model.md `firms.balance_cents` and data-model.md `firms.uuid`, with
  `CREATE UNIQUE INDEX … ON firms (lower(uuid))` and `CHECK (balance_cents >= 0)` — the two
  constraints data-model.md marks load-bearing. Never `[P]`
- [ ] T015 [TEST] Write `spec/integration/payments_schema_spec.rb` asserting the constraints on
  data-model.md `payments.amount_cents` (64-bit, strictly positive), data-model.md
  `payments.payer_firm_id` and data-model.md `payments.payee_firm_id` (foreign keys, and the payer
  may not equal the payee), data-model.md `payments.batch_id` (present and indexed) and
  data-model.md `payments.description` (**nullable** — data-model.md records `description NOT NULL`
  as deliberately absent). Observe it fail and report the failure output before T016 begins
- [ ] T016 Write the `payments` migration in `db/migrate/` creating data-model.md `payments.id`,
  data-model.md `payments.payer_firm_id`, data-model.md `payments.payee_firm_id`, data-model.md
  `payments.amount_cents`, data-model.md `payments.description` and data-model.md
  `payments.batch_id`, each with the type, nullability, check and foreign key data-model.md states
  for it, plus the `batch_id` index FR-018c's reconciliation lookup needs. Never `[P]`
- [ ] T017 [TEST] Write `spec/integration/seeds_spec.rb` asserting the three firms of
  `docs/challenge.md` exist with balances 5,000,000, 50,000 and 200,000 cents and their stated
  identifiers, spelled exactly as the challenge writes them (research.md §6 — the stored text is
  not normalized). Observe it fail and report the failure output before T018 begins
- [ ] T018 Write `db/seeds.rb` creating the three firms of `docs/challenge.md`
- [ ] T019 [TEST] Write `spec/requests/correlation_id_spec.rb` asserting that a response echoes an
  acceptable caller `X-Request-ID`, that a generated id is echoed instead when the header is absent,
  longer than 128 characters, or contains any character outside printable ASCII, and that no log
  line is split by a caller's value (FR-019, FR-019a, research.md §7). Observe it fail and report
  the failure output before T020 begins
- [ ] T020 Implement `app/middleware/correlation_id.rb` and insert it at the very top of the stack
  in `config/application.rb`, so it writes the response header for responses generated below it and
  by the framework (research.md §2)
- [ ] T021 [TEST] Write `spec/unit/structured_log_spec.rb` asserting that each request emits one
  JSON line carrying the correlation id and the outcome, that the line is parseable as JSON so the
  suite asserts on a field rather than a substring, and that nothing in the path writes to the
  database (research.md §10). Observe it fail and report the failure output before T022 begins
- [ ] T022 Implement `app/observability/structured_log.rb` emitting JSON lines to the Rails logger,
  with no database dependency (FR-018a)
- [ ] T023 [TEST] Write `spec/unit/counters_spec.rb` asserting a per-reason counter advances when a
  reason is recorded, that counters are write-only, and that no counter is read while deciding
  anything — Principle V permits them only on those terms (research.md §10). Observe it fail and
  report the failure output before T024 begins
- [ ] T024 Implement `app/observability/counters.rb` as an in-process, decision-free counter registry

**Checkpoint**: the application boots in the container, the schema exists and refuses what it must,
every response carries a correlation id, and the log and counters are assertable.

---

## Phase 3: User Story 1 — A firm pays everyone it owes in one request (Priority: P1) 🎯 MVP

**Goal**: the feature itself. One JSON document in, money moved, `201` out — working end to end
through the real middleware stack, the real controller and real PostgreSQL by the end of this phase.

**Independent Test**: seed the three firms of `docs/challenge.md`, submit the sample request, and
assert `201`, the balances $36,748.75 / $1,700.75 / $14,050.50 to the cent, and three payment rows
sharing one `batch_id` (quickstart.md scenario 1, SC-002).

- [ ] T025 [TEST] [US1] Write `spec/unit/amount_spec.rb` asserting `"6250"` → 625,000,
  `"5800.5"` → 580,050, and `"1200.75"` → 120,075 and `"0.10"` → 10 — values with no exact binary
  representation, which is the proof no float is on the path; that `"0"`, `"-5.00"`, `"1.005"`,
  `"1,200.75"`, `""` and `"01.00"` are each refused rather than adjusted; that an amount above
  2,147,483,647 cents is refused (FR-004b); and, by execution, that 1,000 × 2,147,483,647 is
  2,147,483,647,000 and below the 64-bit maximum, which FR-004c requires asserted rather than
  inferred. Covers data-model.md `payments.amount_cents`. Observe it fail and report the failure
  output before T026 begins
- [ ] T026 [US1] Implement `app/validation/amount.rb`: the strict regex of research.md §5 followed
  by string decomposition to integer cents for data-model.md `payments.amount_cents`. No `Float`,
  no `BigDecimal`, no rounding anywhere in the file (Principle IV)
- [ ] T027 [TEST] [US1] Write `spec/unit/json_parse_behaviour_spec.rb` driving the **installed**
  json gem with the exact options of research.md §3 — `allow_duplicate_key: false`,
  `max_nesting: 4`, `create_additions: false`, after a UTF-8 validity pre-check — across the
  FR-009g "not a readable document" cases, asserting what it does rather than what its changelog
  says. This discharges the part of execution obligation 1 that `document_reader.rb` depends on:
  the gem's duplicate-key default changed at 2.13 and changes again at 3.0, and the changelog is
  silent on trailing data and on invalid UTF-8. The endpoint-level half of the obligation is T078.
  Observe it fail and report the failure output before T028 begins
- [ ] T028 [US1] Implement `app/validation/fault.rb` (error code, field path, broken rule — the
  three fields `BadRequest` carries in contracts/openapi.yaml) and
  `app/validation/document_reader.rb`, turning raw bytes into either a parsed document or one fault,
  per research.md §3
- [ ] T029 [TEST] [US1] Write `spec/unit/contract_validator_spec.rb` asserting conformance stage 3
  of research.md §4: a missing field, a wrong type, an unknown field at either level, an empty
  `payments` list, more than 1,000 payments, an amount above the per-payment limit, and each
  description rule each produce `400` with the error code contracts/openapi.yaml names. Covers
  data-model.md `payments.description` — at most 500 Unicode code points, a surrogate escape pair
  counting as one, at least one non-whitespace character, and neither NUL nor U+FFFD — and
  data-model.md `payments.amount_cents`. Observe it fail and report the failure output before T030
  begins
- [ ] T030 [US1] Implement `app/validation/contract_validator.rb`, reporting the first fault in
  document order and only that one (research.md §4, FR-009a), and settling in full before any
  connection is checked out
- [ ] T031 [TEST] [US1] Write `spec/unit/business_rules_spec.rb` asserting that a payee equal to the
  payer denies the whole request with `422`, including when the two identifiers are the same UUID in
  different letter cases, and that this is decided without any stored data (FR-012, FR-001a,
  research.md §4). Observe it fail and report the failure output before T032 begins
- [ ] T032 [US1] Implement `app/validation/business_rules.rb` with the self-payment check folding
  case, and the stored-data rules left to the transaction
- [ ] T033 [TEST] [US1] Write `spec/requests/transport_gate_spec.rb` asserting that a missing or
  `text/plain` `Content-Type` is `415` before the body is touched, that a body over 4 MiB is `413`
  **without being read to its end**, and that an accepted request's raw bytes reach the controller
  unparsed and still binary-encoded (FR-009d, FR-009e, research.md §2). Observe it fail and report
  the failure output before T034 begins
- [ ] T034 [US1] Implement `app/middleware/raw_body_gate.rb` and insert it directly beneath the
  correlation-id middleware in `config/application.rb`: content type, bounded chunked read with the
  4 MiB ceiling, raw bytes stored under an env key and never parsed, other paths passed through
- [ ] T035 [TEST] [US1] Write `spec/integration/firm_locker_spec.rb` asserting that the lock is a
  single `SELECT id, uuid, balance_cents FROM firms WHERE lower(uuid) = ANY($1) ORDER BY id FOR
  UPDATE`, that it is the **first** statement of the transaction, that the identifier set is the
  distinct folded set of payer plus payees, and that an upper-cased identifier reaches the firm it
  names rather than being reported unknown — part of execution obligation 4 (FR-016a, FR-016b,
  FR-001a, research.md §6, §8). Observe it fail and report the failure output before T036 begins
- [ ] T036 [US1] Implement `app/persistence/firm_locker.rb` as that one handwritten statement,
  executed through `exec_query` with bind parameters, reading data-model.md `firms.id`,
  data-model.md `firms.uuid` and data-model.md `firms.balance_cents`. On the transaction path —
  never `[P]`
- [ ] T037 [TEST] [US1] Write `spec/integration/balance_writer_spec.rb` asserting the debit and
  credit statements move exactly the cents given, as integers, through bind parameters, and that no
  code path in the file converts a balance to a float (data-model.md `firms.balance_cents`,
  Principle IV). Observe it fail and report the failure output before T038 begins
- [ ] T038 [US1] Implement `app/persistence/balance_writer.rb` with the handwritten `UPDATE`
  statements of research.md §8. On the transaction path — never `[P]`
- [ ] T039 [TEST] [US1] Write `spec/integration/payment_writer_spec.rb` asserting one multi-row
  `INSERT` writes every payment of the request, that all rows share the one `batch_id`
  (data-model.md `payments.batch_id`), and that data-model.md `payments.description` is stored
  byte-for-byte as submitted — including surrounding spaces, which are never trimmed (US4 scenario
  20, FR-002b). Observe it fail and report the failure output before T040 begins
- [ ] T040 [US1] Implement `app/persistence/payment_writer.rb` with the handwritten multi-row
  `INSERT` of research.md §8, binding data-model.md `payments.payer_firm_id`, data-model.md
  `payments.payee_firm_id`, data-model.md `payments.amount_cents`, data-model.md
  `payments.description` and data-model.md `payments.batch_id`. Bind parameters are
  non-negotiable: a description is caller-controlled free
  text including quotes. On the transaction path — never `[P]`
- [ ] T041 [TEST] [US1] Write `spec/integration/bulk_payment_service_spec.rb` asserting that one
  request is one transaction, that the ordered lock is its first statement, that a payee named twice
  receives one `UPDATE` carrying the summed credit while two payment rows are written (US1 scenario
  3), that the `batch_id` is generated by the service and never derived from anything the caller
  sent (FR-018d), and that the total debited equals the total credited (FR-017). Observe it fail and
  report the failure output before T042 begins
- [ ] T042 [US1] Implement `app/services/bulk_payment_service.rb` — the **only** place
  `ActiveRecord::Base.transaction` appears (Principle V), building the folded lock set and the
  folded credit map and calling the three persistence objects in the order of research.md §8. On
  the transaction path — never `[P]`
- [ ] T043 [TEST] [US1] Write `spec/integration/sample_request_spec.rb` submitting the sample
  request of `docs/challenge.md` through the real endpoint and asserting `201` with an empty body,
  the correlation id echoed, balances 3,674,875 / 170,075 / 1,405,050 cents, and three payment rows
  with the right payer, payee, amount and description sharing one `batch_id` — quickstart.md
  scenario 1 and SC-002. Observe it fail and report the failure output before T044 begins
- [ ] T044 [US1] Implement `config/routes.rb` with `POST /bulk_payments` and
  `app/controllers/bulk_payments_controller.rb`, reading the raw bytes from the env key and never
  calling `params`, returning `201` with an empty body on acceptance (FR-008, FR-011)

**Checkpoint**: US1 works end to end. The challenge's sample request is applied exactly, through the
real stack and real PostgreSQL, and is demonstrable with the `curl` in quickstart.md.

---

## Phase 4: User Story 2 — A firm without the funds is refused the whole request (Priority: P2)

**Goal**: an unaffordable request is denied in its entirety and leaves the database
indistinguishable from its prior state.

**Independent Test**: seed a payer below the request total, submit, assert `422` with an empty body,
then compare every balance and the whole `payments` table against a snapshot taken before
(quickstart.md scenario 3).

- [ ] T045 [TEST] [US2] Write `spec/integration/insufficient_funds_spec.rb` asserting `422` with an
  empty body for a payer one cent short, that a request whose payer could afford its first payment
  but not all of them leaves **not even the affordable one**, and that a full before/after snapshot
  of balances and `payments` is identical (US2 scenarios 1–3, SC-004). Observe it fail and report
  the failure output before T046 begins
- [ ] T046 [US2] Add the funds comparison to `app/services/bulk_payment_service.rb` against the
  balance read from the locked set — never by an earlier unlocked read (FR-005, FR-006, FR-016a) —
  and return `422` with an empty body from `app/controllers/bulk_payments_controller.rb`. On the
  transaction path — never `[P]`
- [ ] T047 [TEST] [US2] Write `spec/integration/denial_logging_spec.rb` asserting that an
  insufficient-funds denial writes exactly one log entry naming that reason and carrying the
  correlation id, that the reason's counter advanced, and that the reason appears **nowhere** in the
  response (FR-011a, FR-011). Observe it fail and report the failure output before T048 begins
- [ ] T048 [US2] Wire `app/observability/structured_log.rb` and `app/observability/counters.rb` into
  the denial path of `app/services/bulk_payment_service.rb`

**Checkpoint**: US1 and US2 both work. Money moves when it can and nothing moves when it cannot.

---

## Phase 5: User Story 3 — Concurrent requests never overdraw a balance (Priority: P3)

**Goal**: the locking argument of FR-016a demonstrated rather than reasoned about. This is execution
obligation 2 of plan.md: PostgreSQL's lock-acquisition order for the ordered `SELECT … FOR UPDATE`
may not be argued from the SQL, and FR-016c forbids arguing it from the design.

**Independent Test**: seed a payer that can afford either of two requests but not both, fire them
concurrently, and assert exactly one `201`, one `422`, and a correct non-negative balance
(quickstart.md scenario 4).

Each example below runs enough times to be meaningful rather than once. Where an example passes on
its first run, its paired task is discharged by **recording the run's output as the evidence FR-016c
requires** and stating that no code changed — an absent failure is a finding here, not a skipped
step.

- [ ] T049 [US3] Configure the `:concurrency` profile in `spec/rails_helper.rb`: transactional
  fixtures off, real threads with independent connections, truncation between examples. This is
  harness configuration rather than behaviour, so it has no paired test — T050 is what proves it
  works. A shared wrapping transaction would make every example below prove nothing (research.md
  §11). Never `[P]`
- [ ] T050 [TEST] [US3] Write `spec/concurrency/shared_payer_spec.rb`: a payer that can afford
  either of two concurrent requests but not both. Assert exactly one `201`, one `422`, a final
  balance of zero, and never a negative balance (US3 scenario 1, SC-005). Observe the result and
  report the output before T051 begins
- [ ] T051 [US3] Make T050 green: if it failed, correct the locking statement in
  `app/persistence/firm_locker.rb` or its position as the transaction's first statement in
  `app/services/bulk_payment_service.rb`; if it passed, record the run's output as FR-016c evidence
  and state that no code changed. On the transaction path — never `[P]`
- [ ] T052 [TEST] [US3] Write `spec/concurrency/mutual_payment_spec.rb`: A pays B while B pays A,
  fired together — once with both payers funded, once with only one. Assert two `201`s in the first
  case, one `201` and one `422` in the second, and in both that **no deadlock error reaches any
  caller** and every balance equals its start minus what it paid plus what it received (US3
  scenarios 5–6, FR-016c). This is the central evidence for execution obligation 2. Observe the
  result and report the output before T053 begins
- [ ] T053 [US3] Make T052 green, or record the run's output as the obligation-2 evidence and state
  that no code changed. On the transaction path — never `[P]`
- [ ] T054 [TEST] [US3] Write `spec/concurrency/reverse_order_overlap_spec.rb`: two payers whose
  payee lists overlap in opposite orders of each other. Assert both are answered, neither with a
  deadlock, and each payee holds the sum of its credits (US3 scenario 4). Observe the result and
  report the output before T055 begins
- [ ] T055 [US3] Make T054 green, or record the run's output as evidence and state that no code
  changed. On the transaction path — never `[P]`
- [ ] T056 [TEST] [US3] Write `spec/concurrency/money_conservation_spec.rb`: many concurrent
  requests against one payer. Assert the sum of all firm balances after equals the sum before, that
  the payer's balance equals its start minus the total of the **accepted** requests only, and that
  no balance is ever negative (US3 scenarios 2–3, SC-003, FR-017). Observe the result and report the
  output before T057 begins
- [ ] T057 [US3] Make T056 green, or record the run's output as evidence and state that no code
  changed. On the transaction path — never `[P]`
- [ ] T058 [TEST] [US3] Write `spec/concurrency/folded_duplicate_payee_spec.rb`: an accepted request
  naming one payee twice, in the same case and in different cases. Assert the firm's row is locked
  **once**, it is credited the sum of both payments, and two separate payment rows exist (US3
  scenario 7, US4 scenario 33, FR-016b, FR-001a — the rest of execution obligation 4). Observe it
  fail and report the failure output before T059 begins
- [ ] T059 [US3] Fold case in the distinct lock set and the credit map of
  `app/services/bulk_payment_service.rb`, so a payee named twice in different cases is one locked
  row and one summed credit (data-model.md, "Why the folding reaches past the index"). On the
  transaction path — never `[P]`

**Checkpoint**: the deadlock-freedom and no-overdraft claims are demonstrated by execution against
real PostgreSQL, and execution obligations 2 and 4 are discharged.

---

## Phase 6: User Story 4 — A request the platform will not honour changes nothing (Priority: P4)

**Goal**: every refusal answered with the status contracts/openapi.yaml names, on the right side of
the operator's line — `400` where the request is not in accordance with the contract, `422` where it
conforms and a business rule denies it (research.md §4) — and nothing persisted either way.

**Independent Test**: submit each refusable shape in turn and assert the status, the logged reason,
and that no balance and no payment record changed (quickstart.md scenarios 5, 5a, 5b, 6, 7, 8).

- [ ] T060 [TEST] [US4] Write `spec/requests/routing_spec.rb` asserting an unrecognised path is
  `404` and a `GET` or `PUT` on the endpoint is `405` carrying `Allow: POST`, both with the
  correlation id (US4 scenarios 21–22, FR-009d). Observe it fail and report the failure output
  before T061 begins
- [ ] T061 [US4] Add the `405` route and the `404` catch-all to `config/routes.rb` and implement
  `app/controllers/errors_controller.rb`, leaving path knowledge in the routing table rather than
  duplicating it into the gate (research.md §2)
- [ ] T062 [TEST] [US4] Write `spec/requests/bad_request_body_spec.rb` asserting that every `400`
  carries an error code from the twelve contracts/openapi.yaml enumerates, the failing field's path
  in the form `payments[3].amount`, and the rule broken — and that the submitted value is **not**
  echoed back (FR-009a, SC-011, quickstart.md scenario 8). Observe it fail and report the failure
  output before T063 begins
- [ ] T063 [US4] Map `app/validation/fault.rb` onto the `BadRequest` body of
  contracts/openapi.yaml in `app/controllers/bulk_payments_controller.rb`
- [ ] T064 [TEST] [US4] Write `spec/requests/unknown_field_and_empty_list_spec.rb` asserting that a
  field the contract does not define — at the root and inside a payment — is `400` with
  `error: unknown_field` naming the offending field, and that an empty `payments` list is `400` with
  `error: empty_payments`. **Not** a bare `422`: these are the two rules the operator's line moved
  (research.md §4a), and the cases most likely to be written from the stale spec wording. Observe it
  fail and report the failure output before T065 begins
- [ ] T065 [US4] Implement the unknown-field and empty-list rules in
  `app/validation/contract_validator.rb`, decided before the transaction opens (FR-013c, FR-013)
- [ ] T066 [TEST] [US4] Write `spec/requests/description_rules_spec.rb` asserting: 501 code points →
  `400` and exactly 500 → stored; 500 non-ASCII characters → accepted, proving the limit counts
  characters not bytes; 500 surrogate escape pairs → accepted, proving it counts code points not
  UTF-16 units (US4 scenario 19a); `""` and `"   "` → `400`, as is a description of only newlines
  and tabs, which is whitespace-only; `\u0000` and U+FFFD → `400`, never accepted with the character
  removed; an **escaped** newline or tab → accepted and stored intact; surrounding spaces preserved.
  Covers data-model.md `payments.description`. Observe it fail and report the failure output before
  T067 begins
- [ ] T067 [US4] Implement the code-point count, the non-blank check and the two forbidden
  characters in `app/validation/contract_validator.rb` (FR-002a, FR-002b)
- [ ] T068 [TEST] [US4] Write `spec/requests/request_limits_spec.rb` asserting 1,001 payments →
  `400` with `too_many_payments` and exactly 1,000 → processed, and `"21474836.48"` → `400` with
  `amount_above_limit` — asserting in both cases that **no balance was read** (US4 scenarios 10–11,
  FR-004b, FR-013b). Observe it fail and report the failure output before T069 begins
- [ ] T069 [US4] Implement the per-request count limit and the per-payment amount limit in
  `app/validation/contract_validator.rb`
- [ ] T070 [TEST] [US4] Write `spec/integration/unknown_firm_spec.rb` asserting that a
  `payer_firm_uuid` naming no firm, and a single `payee_firm_uuid` naming no firm among otherwise
  valid payments, each deny the whole request with `422` and an empty body, persisting nothing (US4
  scenarios 4–5). Observe it fail and report the failure output before T071 begins
- [ ] T071 [US4] Implement the row-count check on the locked set in
  `app/services/bulk_payment_service.rb` — fewer rows than distinct folded identifiers means a firm
  does not exist (research.md §8). On the transaction path — never `[P]`
- [ ] T072 [TEST] [US4] Write `spec/integration/payee_ceiling_spec.rb` seeding a payee one cent
  below the 64-bit maximum and crediting it two cents. Assert `422`, the reason logged as a
  storage-ceiling denial, nothing persisted, and **no database error** — a foreseeable condition must
  not reach the caller as an unknown outcome (US4 scenario 12, FR-013a, quickstart.md scenario 12).
  Observe it fail and report the failure output before T073 begins
- [ ] T073 [US4] Implement the ceiling check in `app/services/bulk_payment_service.rb` in Ruby
  against the balance read under the lock, before the `UPDATE` is issued, against data-model.md
  `firms.balance_cents`. On the transaction path — never `[P]`
- [ ] T074 [TEST] [US4] Write `spec/requests/denial_indistinguishability_spec.rb` producing a denial
  from each of the five business-rule reasons — insufficient funds, unknown payer, unknown payee,
  self-payment, payee at the ceiling — and comparing the responses byte for byte, headers included,
  allowing only the correlation id to differ. Separately assert that a self-payment denial and every
  `400` lock **no row** and use no connection for a stored-data read (FR-011, SC-008, US4 scenarios
  8 and 28, quickstart.md scenario 7). Observe it fail and report the failure output before T075
  begins
- [ ] T075 [US4] Make every denial identical at the boundary in
  `app/controllers/bulk_payments_controller.rb`, and move any check that reached for a connection
  earlier than its stage in research.md §4 permits
- [ ] T076 [TEST] [US4] Write `spec/hostile/no_five_hundred_spec.rb` driving the whole FR-009c
  corpus through the real endpoint — empty body, truncated document, invalid UTF-8, deep nesting, a
  number too large to represent, a body over 4 MiB, the wrong value type in each field one at a
  time, an array root, a bare-string root, trailing data, `"amount"` twice, and a
  `Content-Encoding: gzip` body to confirm nothing above the application expands it — asserting no
  response is `500` and every response carries a correlation id (FR-009b, FR-009c, SC-010,
  quickstart.md scenario 5). Observe it fail and report the failure output before T077 begins
- [ ] T077 [US4] Correct whatever the corpus found, in `app/middleware/raw_body_gate.rb`,
  `app/validation/document_reader.rb` or `app/controllers/bulk_payments_controller.rb`, until no
  member of the corpus produces `500`
- [ ] T078 [TEST] [US4] Write `spec/hostile/json_edge_cases_spec.rb` as a table-driven suite, one
  example per case **enumerated in FR-009g itself** rather than paraphrased from quickstart.md,
  executed against the running endpoint and asserting each case's exact stated status — including
  the group that **must be accepted**, without which the suite would pass against a validator that
  refuses everything. Place the raw-unescaped-newline case (`400`, invalid JSON) immediately beside
  the escaped-`\n` case (accepted, stored intact). This completes execution obligation 1 and
  SC-010a. Observe it fail and report the failure output before T079 begins
- [ ] T079 [US4] Correct `app/validation/document_reader.rb` and
  `app/validation/contract_validator.rb` until every FR-009g case produces its stated status, and
  report the count of cases executed against the count FR-009g enumerates
- [ ] T080 [TEST] [US4] Write `spec/hostile/maximal_request_spec.rb` submitting 1,000 payments each
  carrying 500 non-BMP code points — every field at its stated limit, roughly 6.1 MB once escaped —
  and asserting `413` from `app/middleware/raw_body_gate.rb`, returned **before any field validation
  runs** and without the body being read to its end. The three limits are independent, and this is
  where that shows: FR-002c's ~2 MB figure is what four bytes per character yields, while a non-BMP
  code point written as a surrogate escape pair costs twelve, so a request at all three limits at
  once is well past the 4 MiB gate (FR-002a, FR-009d, FR-009e, FR-013b). Observe it fail and report
  the failure output before T081 begins
- [ ] T081 [US4] Make T080 green: if the gate let the body through to field validation, correct the
  bounded chunked read and the ceiling in `app/middleware/raw_body_gate.rb`; if it passed, record
  the run's output and the body size the example measured, and state that no code changed

**Checkpoint**: every refusal in the contract is answered as the contract states, nothing is
persisted for any of them, no caller input produces a `500`, and execution obligation 1 is
discharged.

---

## Phase 7: User Story 5 — An indeterminate outcome is reported as indeterminate (Priority: P5)

**Goal**: the one remaining way the platform could lie about money, closed. `500` means exactly one
thing, `503` means a retry is safe, and the marker is recorded while the database is unreachable.

**Independent Test**: force a failure at commit time, assert `500`, and assert the log and counter
carry the marker with no database write having been needed (quickstart.md scenario 10).

- [ ] T082 [TEST] [US5] Write `spec/unit/outcome_classifier_spec.rb` asserting the table of
  research.md §9 exactly: no connection obtainable → `503`; a definite rollback, SQLSTATE 40001 or
  40P01, or any error before the commit was issued → `503`; any error once the commit has been
  issued and not definitively rolled back → `500`; and `PG::QueryCanceled` classified by the
  commit-issued flag on both sides of it. Observe it fail and report the failure output before T083
  begins
- [ ] T083 [US5] Implement `app/services/outcome_classifier.rb` and the commit-issued flag in
  `app/services/bulk_payment_service.rb`, so the distinction lives in one place rather than in the
  shape of an exception message (FR-018, FR-018b). On the transaction path — never `[P]`
- [ ] T084 [TEST] [US5] Write `spec/integration/indeterminate_outcome_spec.rb` forcing an ambiguous
  failure at commit time. Assert `500`, the correlation id on the response, an indeterminate-outcome
  log entry carrying that id, the dedicated counter advanced, that the marker needed **no database
  write**, and that recording still succeeds with the database entirely unreachable (US5 scenarios
  1–3, FR-018a, SC-007, SC-007a). Observe it fail and report the failure output before T085 begins
- [ ] T085 [US5] Implement the indeterminate-outcome marker in
  `app/services/bulk_payment_service.rb` through `app/observability/structured_log.rb` and
  `app/observability/counters.rb` only
- [ ] T086 [TEST] [US5] Write `spec/integration/safe_retry_spec.rb` forcing a failure that
  definitely wrote nothing — no connection obtainable, a definite rollback, and a firm's row held
  under `FOR UPDATE` by another transaction for longer than the `lock_timeout` T008 set — and
  asserting `503` rather than `500` in each case, with a log line saying a retry is safe. For the
  held-row case, assert additionally that the request is answered rather than waiting indefinitely
  and that the branch taken in `app/services/outcome_classifier.rb` is the `PG::QueryCanceled` one
  (US5 scenario 4, FR-018b, research.md §9). Observe it fail and report the failure output before
  T087 begins
- [ ] T087 [US5] Implement the `503` path in `app/controllers/bulk_payments_controller.rb` and its
  log line
- [ ] T088 [TEST] [US5] Write `spec/integration/batch_atomicity_spec.rb` asserting that after an
  indeterminate outcome either every payment row of that request is present or none is — never part
  — and that the rows present are found together by their shared `batch_id` (US5 scenario 5, FR-014,
  FR-018c, data-model.md `payments.batch_id`). Observe it fail and report the failure output before
  T089 begins
- [ ] T089 [US5] Correct whatever the example found in `app/services/bulk_payment_service.rb`, so
  the transaction boundary makes the partial state unreachable. On the transaction path — never
  `[P]`
- [ ] T090 [TEST] [US5] Extend `spec/requests/correlation_id_spec.rb` to assert the id is echoed on
  **all five** of `201`, `400`, `422`, `500` and `503`, and appears on the log lines for each —
  completing quickstart.md scenario 9 now that `500` and `503` exist (FR-019). Observe it fail and
  report the failure output before T091 begins
- [ ] T091 [US5] Close whichever of the five statuses was not carrying the id, in
  `app/middleware/correlation_id.rb`

**Checkpoint**: all five stories work. `500` is reserved for the one thing it means.

---

## Phase 8: Polish, documentation and the contract check

**Purpose**: the obligations the specification places outside the code, and a reconciliation of the
published contract against what the implementation was observed to return.

- [ ] T092 [P] Write `README.md` covering everything FR-020 requires and everything Principle III
  requires:
  - **every schema departure from `docs/challenge.md`, with why each exists**: the added
    `payments.batch_id` column (FR-018c), and the widening of `firms.balance_cents` and
    `payments.amount_cents` to 64-bit (FR-004a) — all three as data-model.md states them, together
    with the one constraint that departs from the challenge, `UNIQUE INDEX (lower(uuid))` for
    FR-001a;
  - that an unknown outcome is resolved by **reconciling `batch_id` against the payer's balance,
    not by retrying**, because there is no idempotency;
  - the caller-observable constraints: the per-payment limit of 2,147,483,647 cents (FR-004b), the
    1,000-payment limit (FR-013b), the 500-code-point description limit (FR-002a), and the 4 MiB
    body ceiling (FR-009e) — stating that these four are **independent** of one another, that
    satisfying one is no guarantee of satisfying another, and in particular that a request sitting
    at the body ceiling, the payment limit and the description limit all at once is refused by the
    size gate with `413` before any field is looked at, because FR-002c's ~2 MB figure is what four
    bytes per character yields while an escaped non-BMP code point costs twelve (T080). State what
    FR-002c now requires stated: that a request at the field limits occupies anywhere from about
    2 MB to roughly 6.1 MB depending on how its code points are encoded, and that the 4 MiB ceiling
    is set independently of those limits rather than derived from them;
  - **every declared gap**: the Out of Scope list of spec.md — idempotency and duplicate-submission
    handling (a retry after an unknown outcome may pay twice), authentication and authorisation,
    firm creation and any money movement other than firm-to-firm bulk payment, reversal and
    amendment, listing and reporting, storing the request as an entity, multi-currency, and rate
    limiting;
  - **every decision research.md marks "(derived, not stated)"**, so a reader can correct them: the
    4 MiB figure itself, the 128-character printable-ASCII correlation-id bound (FR-019a), reporting
    only the first fault in document order, leaving 404 and 405 to routing, not normalizing stored
    identifiers, the JSON-lines log format, the `PG::QueryCanceled` classification, and transactional
    fixtures being off for the concurrency suite
- [ ] T093 [P] Write `spec/integration/no_description_in_logs_spec.rb` asserting that no log line
  emitted by any path contains any part of a description, including one carrying a newline —
  FR-002d, asserted rather than reviewed, because a caller-controlled newline in a log line is a
  forged log entry
- [ ] T094 Reconcile `contracts/openapi.yaml` against the statuses the implementation was **observed
  to return**: collect every status the suite actually produced, compare against the nine responses
  the document declares (`201`, `400`, `404`, `405`, `413`, `415`, `422`, `500`, `503`) and the
  twelve `BadRequest` error codes it enumerates, and amend whichever side is wrong — stating in the
  commit which one moved and why. A status the implementation returns and the contract does not
  declare, or an error code the contract enumerates and no example ever produced, is a defect in one
  of the two
- [ ] T095 Run `bundle exec rspec` in full inside the devcontainer and execute all fourteen
  validation scenarios of quickstart.md. Nothing skipped, pending or quarantined — Principle I
  treats a skipped example as a subject that is not done. Report the summary line
- [ ] T096 Record the discharge of each of the four execution obligations in the Constitution Check
  of plan.md, naming for each the example that proved it and the run that passed: the FR-009g JSON
  corpus (T027 and T078), PostgreSQL lock-acquisition order (T052), the absence of a parser or
  decompressor in the assembled stack (T011), and case-insensitive identifier handling end to end
  (T013, T035, T058)
- [ ] T097 Place the unedited LLM session logs under `docs/ai-logs/`, one file per session, verbatim
  — not summarized, not cleaned, not reordered, nothing elided — and add a line to `README.md`
  naming the directory and saying what it holds. `docs/challenge.md` asks for the raw back-and-forth
  as a deliverable and the constitution's "AI conversation logs" clause makes retaining it verbatim
  a project obligation, so leaving it unrecorded is the silence Principle III treats as a defect.
  This is not a Principle II addition: the requirement is stated, in `docs/challenge.md` and the
  constitution rather than in spec.md

---

## Dependencies & Execution Order

### Phase dependencies

- **Setup (T001–T002)**: nothing precedes the container.
- **Foundational (T003–T024)**: depends on Setup. Blocks every user story. The correlation id and
  the log and counters are here rather than in a story because FR-019 admits no response without an
  id and FR-011a makes the log a tested output of the first denial.
- **US1 (T025–T044)**: depends on Foundational. Working end to end on completion.
- **US2 (T045–T048)**: depends on US1 — the denial path is a branch of US1's transaction.
- **US3 (T049–T059)**: depends on US2 — the shared-payer example cannot assert one `201` and one
  `422` until both paths exist.
- **US4 (T060–T081)**: depends on US1 for the endpoint, and on US2 for the shape of a denial.
- **US5 (T082–T091)**: depends on US1 for a transaction to fail inside, and on US4 for the
  correlation-id coverage it completes.
- **Polish (T092–T097)**: T094 and T095 depend on every story; T092 and T093 depend only on the
  schema and the log existing; T097 depends on no code at all and sits here only because the
  session logs are complete when the work is.

The stories are **not** independent of one another here, and this plan does not pretend they are.
This is one endpoint deciding one document: US2's denial is a branch of US1's transaction, and US3
observes US1 and US2 under concurrency. Each phase is still an independently *testable* increment
with its own checkpoint.

### Within each story

Test, then the implementation it unlocks, alternating. Every test task's failure is observed and its
output reported before the paired task begins. The order inside a story runs inward from the
request: validation that needs nothing, then validation that needs the parsed document, then
persistence, then the transaction, then the transport that carries it.

### Parallel opportunities

Deliberately almost none. T092 and T093 are the only `[P]` tasks in the file: one writes `README.md`
and the other one new spec file, and neither touches a file another incomplete task touches. Every
other task either shares a file with its neighbour, configures the harness, writes a migration, or
sits on the transaction path — the three categories excluded outright. Marking more would be a claim
about file disjointness that is not true here.

---

## Implementation Strategy

### MVP

Phases 1–3 (T001–T044). That is the challenge's sample request applied exactly, end to end, through
the real middleware stack and real PostgreSQL. It is demonstrable with the `curl` in quickstart.md
and it is the whole value of the feature on its own.

### Incremental delivery

1. T001–T024 — the container, the schema, the correlation id, the log.
2. T025–T044 — **US1**: money moves. Stop and run quickstart.md scenario 1.
3. T045–T048 — **US2**: money does not move when it cannot. Stop and run scenario 3.
4. T049–T059 — **US3**: it holds under concurrency. Stop and run scenario 4.
5. T060–T081 — **US4**: every refusal is the status the contract names. Stop and run scenarios 5,
   5a, 5b, 6, 7 and 8.
6. T082–T091 — **US5**: an unknown outcome says so. Stop and run scenario 10.
7. T092–T097 — the README, the log assertion, the contract reconciliation, the full suite, the
   session logs.

### Notes

- A test task is complete when its failure has been **seen**, not when it has been written. If an
  example passes on its first run, say so and say what that means — in the concurrency phase it is
  the evidence FR-016c asks for; anywhere else it means the test does not test what it claims.
- Nothing here adds a dependency, a column, an endpoint or a config surface the specification does
  not require (Principle II). The `Gemfile` stays at five gems.
- The full suite passes before any commit. A skipped example is not a pass.
