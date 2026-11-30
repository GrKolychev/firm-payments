# Implementation Plan: Bulk Firm Payments

**Branch**: `001-bulk-firm-payments` | **Date**: 2026-11-29 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `/specs/001-bulk-firm-payments/spec.md`

## Summary

A firm submits one JSON document listing every payment it wants to make. The service decides the
whole document as one unit — applied (201), rejected (400 with a field path), denied (422, empty
body), or indeterminate (500) — and never partially.

The two refusal classes divide on one question, set by the operator on 2026-11-29: **400 means the
request is not in accordance with the contract; 422 means it conforms and a business rule denies
it.** This replaced the readable-versus-understood line, moving two rules — an unknown field, and an
empty `payments` list — from 422 to 400. `spec.md` was amended accordingly on the same day; see
research.md §4 for the line and §4a for the passages it changed.

The technical approach has three deliberate shapes:

1. **The request body is bytes until the service says otherwise.** A Rack gate sitting above the
   Rails stack settles correlation id, path, method, content type and size, then hands the
   controller the raw bytes. Rails parameter parsing is disabled outright, so no framework parser
   ever sees caller input and no framework parser can produce a 500 (FR-009b).
2. **Money moves through handwritten SQL.** ActiveRecord supplies migrations, the connection pool
   and the test harness. Every statement that reads or writes a balance or inserts a payment is
   written by hand with bind parameters, so the statement the database runs is the statement in
   the repository — including the single ordered `SELECT … FOR UPDATE` on which Principle V's
   deadlock-freedom rests.
3. **Validation is layered by what it needs.** Contract conformance is settled in full before a
   connection is checked out, so no request refused with 400 ever locks a row; of the business
   rules, only self-payment is decidable without stored data, and firm existence, funds and the
   payee ceiling require the transaction. One transaction per request, opened in the service layer,
   in one place.

## Technical Context

**Language/Version**: Ruby 4.0.10 (released 2026-11-18, current stable)

**Primary Dependencies**: Rails 8.1.4.1 in API-only mode (`--api`); `pg`; `json` (explicitly
pinned, parsed with `allow_duplicate_key: false`, `max_nesting: 4`); `puma`. No HTTP client, no
serializer gem, no validation gem — nothing the spec does not require (Principle II).

**Storage**: PostgreSQL 18 (current major). Two tables, `firms` and `payments`, per
`docs/challenge.md`, with the deviations FR-004a and FR-018c require.

**Testing**: RSpec (`rspec-rails`). Unit specs for amount parsing, cents arithmetic, document
validation and outcome classification — no database. Request specs for the whole transport path.
PostgreSQL-backed integration and concurrency specs for locking, atomicity and money conservation.
SQLite is not present in the project at all.

**Target Platform**: Linux container. Development, test and the PostgreSQL instance all run inside
the devcontainer (`.devcontainer/devcontainer.json` + Compose service for PostgreSQL). The suite is
never run against a host-installed Ruby or database.

**Project Type**: Single HTTP service (web-service), one Rails application, no frontend.

**Performance Goals**: None stated by the spec, and none invented. The only latency-shaped
requirement is structural: FR-013b caps a request at 1,000 payments to bound how long one request
holds the payer's row lock. No throughput target is asserted or tested.

**Constraints**:
- Body size ceiling 4 MiB, refused without reading to the end (FR-009d, FR-009e).
- ≤1,000 payments per request; ≤2,147,483,647 cents per payment; ≤500 Unicode characters per
  description.
- Multiple load-balanced instances; no instance-local state participates in any decision.
- No caller input may produce 500 (FR-009b); 500 means exactly one thing (FR-018).

**Scale/Scope**: One endpoint (`POST /bulk_payments`), two tables, five user stories, 29 hostile
input cases, four concurrency scenarios.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-checked after Phase 1 design — see bottom of section.*

| Principle | Gate | Pre-Phase-0 | Post-Phase-1 |
|---|---|---|---|
| I. Verification by Execution | Every requirement lands as an executing RSpec example; red observed before green; no skipped examples | PASS — the spec's acceptance scenarios map 1:1 onto specs; FR-009c, FR-016c and FR-004c explicitly demand execution rather than argument | PASS — `quickstart.md` names the runnable suites; no artifact claims a behaviour proven that is not executed |
| II. Specification-Bounded Implementation | No dependency, column, endpoint or config surface beyond the spec | PASS — dependency list is `rails`, `pg`, `json`, `puma`, `rspec-rails` only | PASS — the two added columns (`payments.batch_id`, widened money columns) are FR-018c and FR-004a; the `batch_id` index is FR-018c's reconciliation lookup. data-model.md now separates load-bearing constraints (`UNIQUE INDEX (lower(uuid))` for FR-001a, `CHECK (balance_cents >= 0)` for FR-016) from those merely restating a validated invariant, and records `description NOT NULL` as deliberately absent. Nothing else is added |
| III. Declared Gaps | Every known gap written where a reader finds it | PASS — spec carries Out of Scope | PASS — research.md records every derived-not-stated decision under its own heading; §4a records the 400/422 amendment and every `spec.md` passage it changed, with the superseded answers left in place and marked; README obligations are enumerated under FR-020 |
| IV. Money Is Integer Cents | No float on any money path; exact decimal parsing; integer columns | PASS | PASS — amounts are converted by string decomposition against a strict regex, never `to_f` and never `BigDecimal#to_f`; both money columns are `bigint`; the inexact-binary-fraction test (`"1200.75"`, `"0.10"`) is required |
| V. One Request, One Transaction | One transaction, service layer, single ordered locking statement first, no shared in-process state | PASS | PASS — `BulkPaymentService#call` is the only place `ActiveRecord::Base.transaction` appears; the ordered `SELECT … FOR UPDATE` is its first statement; observability counters are write-only and participate in no decision |
| VI. No Assumption-Based Implementation | Nothing built on an unverified assumption | **CONDITIONAL** — four dependency semantics were unknown at planning time | PASS **with four execution obligations** (below). Each is recorded in research.md as "must be proven by execution before code depends on it", not assumed |

**The four execution obligations carried out of Phase 0** (Principle VI). None may be assumed from
documentation or recollection; each is a test that runs before the code depending on it is written:

1. **The whole of FR-009g's JSON corpus**, executed against the running endpoint. This is the
   largest of the four and the reason the others exist in the same form: the json gem's
   `allow_duplicate_key` default changed at 2.13 and changes again at 3.0, and its changelog says
   nothing about trailing data or invalid UTF-8. Documentation is not evidence of what the installed
   version does. The corpus includes the cases that must be *accepted* as well as refused —
   escaped newlines and tabs stored intact, and 500 surrogate escape pairs accepted as 500 code
   points.
2. PostgreSQL acquires row locks in the `ORDER BY` order of a `SELECT … ORDER BY id FOR UPDATE`,
   under the plan the optimiser actually chooses for this statement — the whole deadlock-freedom
   argument of FR-016a rests on it, so FR-016c's mutual-payment test is the evidence, not the
   reasoning.
3. The assembled Rails middleware stack contains no body parser and no decompressor above the
   application, asserted against the real stack rather than against configuration intent.
4. Case-insensitive identifier handling, end to end (FR-001a): that the functional unique index
   refuses two firms differing only in case, that an upper-cased identifier reaches the firm it
   names, and that folding governs the self-payment check, the lock set and the credit map — not
   just the index.

**No violations requiring justification.** The Complexity Tracking table below is empty.

### Discharge of the four execution obligations (T096, recorded 2026-11-30)

Each obligation left Phase 0 as "must be proven by execution before code depends on it" — a
**CONDITIONAL** on Principle VI. All four are now discharged. Named below is the example that
proved each and the run that passed, so a reader can re-run the evidence rather than trust this
table. Every run was inside the devcontainer against the compose PostgreSQL 18 service.

| # | Obligation | Proved by | Run |
|---|---|---|---|
| 1 | The whole of FR-009g's JSON corpus, executed against the running endpoint | `spec/unit/json_parse_behaviour_spec.rb` (T027), driving the **installed** json gem | 45 examples, 0 failures |
| | | `spec/hostile/json_edge_cases_spec.rb` (T078), table-driven against the live endpoint | 88 examples, 0 failures |
| 2 | PostgreSQL acquires row locks in the `ORDER BY` order of `SELECT … ORDER BY id FOR UPDATE`, under the plan the optimiser actually chooses | `spec/concurrency/mutual_payment_spec.rb` (T052) — A pays B while B pays A, real threads, independent connections | 12 examples, 0 failures |
| 3 | The assembled middleware stack contains no body parser and no decompressor above the application | `spec/requests/middleware_stack_spec.rb` (T011), asserting against `Rails.application.middleware` and `ActionDispatch::Request.parameter_parsers` | 3 examples, 0 failures |
| 4 | Case-insensitive identifier handling, end to end | `spec/integration/firms_schema_spec.rb` (T013) — the functional unique index refuses two firms differing only in case | 6 examples, 0 failures |
| | | `spec/integration/firm_locker_spec.rb` (T035) — an upper-cased identifier reaches the firm it names, and folding governs the lock set | 18 examples, 0 failures |
| | | `spec/concurrency/folded_duplicate_payee_spec.rb` (T058) — folding governs the credit map: one `UPDATE` carrying the sum, two payment rows | 22 examples, 0 failures |

**Principle VI is therefore PASS unconditionally**, not PASS-with-obligations. Nothing in this
feature now rests on a dependency or database semantic taken from documentation or recollection.

Two points worth keeping visible. Obligation 1 is the reason the other three exist in the same
form: the json gem's `allow_duplicate_key` default changed at 2.13 and changes again at 3.0, and
its changelog says nothing about trailing data or invalid UTF-8 — `spec/unit/json_parse_behaviour_spec.rb`
records the installed version as **json 3.2.0** by execution. And obligation 2 is load-bearing for
FR-016a in a way no amount of reading settles: the deadlock-freedom argument is the lock order, so
the mutual-payment example is the argument's only evidence.

Whole-suite state at the time of this record: **933 examples, 0 failures**, nothing skipped,
pending or quarantined (T095).

## Project Structure

### Documentation (this feature)

```text
specs/001-bulk-firm-payments/
├── plan.md              # This file
├── spec.md              # Feature specification
├── research.md          # Phase 0 output
├── data-model.md        # Phase 1 output
├── quickstart.md        # Phase 1 output
├── contracts/
│   └── openapi.yaml     # Phase 1 output — OpenAPI 3.1 contract
└── tasks.md             # Phase 2 output (/speckit-tasks — NOT created here)
```

### Source Code (repository root)

```text
.devcontainer/
├── devcontainer.json            # Ruby + PostgreSQL dev environment
└── compose.yaml                 # app service + postgres service

app/
├── controllers/
│   ├── bulk_payments_controller.rb   # reads raw bytes from env, never touches params
│   └── errors_controller.rb          # 404 catch-all, 405 for the known path
├── middleware/
│   ├── correlation_id.rb             # FR-019 / FR-019a — top of the stack
│   └── raw_body_gate.rb              # FR-009d — content type, size, raw byte capture
├── validation/
│   ├── document_reader.rb            # bytes → parsed document or a 400 fault
│   ├── contract_validator.rb         # conformance → 400; settles before any connection
│   ├── business_rules.rb             # self-payment → 422; the rest need the transaction
│   ├── amount.rb                     # exact string → integer cents
│   └── fault.rb                      # error code, field path, broken rule
├── services/
│   ├── bulk_payment_service.rb       # THE transaction boundary
│   └── outcome_classifier.rb         # driver error → 422 / 500 / 503
├── persistence/
│   ├── firm_locker.rb                # the single ordered SELECT … FOR UPDATE
│   ├── balance_writer.rb             # debit / credit statements
│   └── payment_writer.rb             # multi-row INSERT with binds
└── observability/
    ├── structured_log.rb             # JSON lines, no database
    └── counters.rb                   # per-reason counters, decision-free

config/
├── routes.rb                         # POST /bulk_payments, 405 path, 404 catch-all
├── application.rb                    # api_only, parameter_parsers cleared, middleware inserts
└── database.yml

db/
├── migrate/                          # firms, payments — migrations only, never hand edits
└── seeds.rb                          # the three firms of docs/challenge.md

spec/
├── unit/                             # amount, validation, classifier — no database
├── requests/                         # transport path: 201/400/404/405/413/415/422/500/503
├── hostile/                          # FR-009c corpus — asserts no response is 500
├── integration/                      # PostgreSQL-backed: atomicity, denial leaves no trace
└── concurrency/                      # FR-016c: overlapping payers, mutual payment, reverse order
```

**Structure Decision**: Single Rails API-only application at the repository root. The directories
above are real paths, not categories: `app/validation`, `app/persistence` and `app/observability`
are plain autoloaded namespaces, not a framework pattern. They exist because the spec draws those
seams itself — what is decidable from the request alone, what requires the transaction, and what
must be recordable while the database is unreachable (FR-018a). No `lib/`, no engines, no service
object base class, no repository abstraction over ActiveRecord.

## Complexity Tracking

> No Constitution Check violations. Nothing to justify.

| Violation | Why Needed | Simpler Alternative Rejected Because |
|-----------|------------|-------------------------------------|
| *(none)* | | |
