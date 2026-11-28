# Firm Payments Constitution

## Core Principles

### I. Verification by Execution (NON-NEGOTIABLE)

Work is done only when a test proves it, by execution, in the repository's suite. Nothing else
counts as evidence: not a passing type check, not a code reading, not a manual curl, not an
assurance that the logic is correct.

- Tests are written before the implementation they cover. A new test MUST be observed failing
  for the intended reason before the code that satisfies it is written.
- A task MUST NOT be reported as complete, in `tasks.md` or in any summary, unless the test run
  that covers it has been executed and passed in that session.
- A test that is skipped, pending, quarantined, or commented out provides no evidence. Its
  subject is NOT done.
- When a run fails, the failure output MUST be reported verbatim rather than characterized.
- Deleting or weakening a test to make a run pass is prohibited. A test may change only when
  the specification it encodes changes.

Rationale: money moves here. The only trustworthy claim about a payment system is one a machine
re-checks on every commit.

### II. Specification-Bounded Implementation

Every line of production code MUST trace to a requirement in the specification. No speculative
generality, no pre-built extension points, no features kept "for later".

- If a change cannot be tied to a stated requirement, it does not get written.
- Abstractions are introduced when two concrete call sites exist, not in anticipation of a
  second one.
- Dependencies, configuration surfaces, endpoints, and database columns beyond those the
  specification requires MUST NOT be added.
- Refactoring that changes no behaviour is permitted and MUST leave the suite green.

Rationale: unrequested code is unspecified code, so no test legitimately covers it and
Principle I cannot be satisfied for it.

### III. Declared Gaps

Anything the specification requires but the implementation does not yet provide MUST be stated
explicitly, in writing, where a reader will find it.

- Every known gap is recorded as an open task in `tasks.md` and, where it affects behaviour a
  caller can observe, in the project README.
- Silence is a defect. An unimplemented requirement that no artifact mentions is treated as a
  constitution violation, not as an oversight.
- Known-missing behaviour MUST NOT be hidden behind a passing test that asserts the weaker
  behaviour without naming it as a gap.

Rationale: a reviewer must be able to tell the difference between "this system does not do X"
and "we forgot about X". Only the first is engineering.

### IV. Money Is Integer Cents

All monetary values are integers of US cents, everywhere inside the service boundary.

- Floating-point types MUST NOT appear in any code path that reads, computes, compares,
  persists, or renders an amount.
- Rounding is prohibited. No rounding, ceiling, flooring, or truncation is applied to money.
- Inbound amount strings (at most two optional decimal places, per the request format) are
  converted to integer cents by exact decimal parsing — `BigDecimal` or string decomposition,
  never `to_f`. A value that is not exactly representable in whole cents is rejected as invalid
  input, never rounded to fit.
- Totals are summed as integers. Balances are stored in an integer column — never a decimal,
  numeric-with-scale, or floating-point column — and compared as integers. The column's width is
  a capacity decision set by the specification: `docs/challenge.md` writes `INTEGER`, and the
  specification may widen it where overflow would otherwise be reachable. Integer-ness is not
  negotiable; width is.
- Tests MUST include an amount whose binary floating-point representation is inexact, proving by
  execution that no float path exists.

Rationale: a single float round-trip silently invents or destroys money, and the error compounds
across bulk payments.

### V. One Request, One Transaction (NON-NEGOTIABLE)

The service runs as multiple load-balanced instances. Correctness MUST therefore rest entirely
on the database, never on anything an instance remembers.

- No shared in-progress state. No in-process cache, class variable, instance-level accumulator,
  queue, mutex, or lock file participates in deciding a request's outcome. Any instance MUST be
  able to serve any request with identical results.
- One bulk payment request is one database transaction. Validation, the funds check, the payer
  debit, every payee credit, and every `payments` row commit together or not at all.
- No partial success. A request that is denied leaves no trace in `payments` and no balance
  changed. There is no state in which some payments of a request exist and others do not.
- Concurrent requests are serialized by pessimistic locks on `firms` rows, acquired in a single
  statement that is the transaction's first, before any balance is read. That statement locks
  every firm the request touches — the payer and every payee — in one order that every
  transaction follows, so no two requests can form a lock cycle. A balance MUST NOT be able to go
  negative under any interleaving, and no interleaving may deadlock.
- Unknown is an outcome, not an exception. When a transaction's result is genuinely
  indeterminate — commit-time timeout, lost connection, ambiguous driver error — the service
  MUST NOT answer 201 or 422. It returns an explicit unknown-result response and records an
  explicit unknown-result event identifying the request, so that the true outcome is established
  by reconciliation against the database rather than guessed by either side.
- Concurrency MUST be verified by execution: the suite includes tests that drive overlapping
  requests — including requests that share a payer, and requests in which two firms pay each
  other — through real PostgreSQL and assert that no money is created, destroyed, or
  double-spent, and that no interleaving deadlocks.

Rationale: every failure mode worth fearing in this system is a concurrency or partial-write
failure, and the only shared truth between instances is the database.

### VI. No Assumption-Based Implementation

Code MUST NOT be built on an unverified assumption. Where a prerequisite for correct
implementation is absent — behaviour the specification leaves undefined, an unknown schema or
contract detail, an unstated error case, unconfirmed library or database semantics, a missing
input, credential, or environment — that gap MUST be raised and resolved explicitly before any
code depending on it is written.

- Guessing is prohibited. A plausible interpretation of an ambiguous requirement is not a
  requirement, and MUST NOT be implemented as though it were one.
- Verify rather than assume. A claim about how a dependency, the database, or the runtime
  behaves is established by reading its documentation or by executing a test that demonstrates
  it — never by recollection, analogy, or plausibility.
- Silent defaults are prohibited. No fallback value, no empty rescue, no "sensible" guess may
  stand in for a missing input, an unhandled case, or absent configuration.
- Resolution is explicit and recorded. Once an open question is answered by the operator or by
  execution, the answer is written into the specification or plan as a decision, and a test
  encodes it. An answer that exists only in conversation has not been resolved.
- When a prerequisite cannot be resolved, work stops at that boundary. Everything not dependent
  on the gap is completed, and the open question is reported as an open question rather than
  filled in.

This principle is the active counterpart of Principle III: III requires that a missing
requirement be stated, VI forbids building over it in the meantime.

Rationale: once an assumption is written into code it is indistinguishable from a requirement,
and nothing in the test suite will flag it — a wrong one in a payment system moves real money
incorrectly.

## Technology and Implementation Constraints

**Language and libraries.** Ruby, with RSpec as the test framework. Commonly used, boring
libraries are preferred over clever ones, and each dependency MUST be justified against a stated
requirement per Principle II. The web framework and the persistence library are deliberately
left to `/speckit-plan` and are not fixed by this constitution.

**Database.** PostgreSQL. The schema is the two tables described in `docs/challenge.md` — `firms`
and `payments` — extended or widened only as this constitution or the specification requires.
Schema changes ship as migrations, never as hand-edited databases.

**Transaction boundaries.** The HTTP layer opens no transaction and makes no business decision.
Exactly one transaction is opened per request, in the application service layer, and its boundary
is visible in one place in the code.

**Test database policy.** Domain logic — amount parsing, cents arithmetic, funds-sufficiency
decisions — is unit-tested in memory with no database. Everything whose correctness depends on
the engine — transactions, row locking, isolation, unique constraints, concurrency — is tested
against real PostgreSQL. SQLite MUST NOT stand in for PostgreSQL in any test that asserts
atomicity, locking, or constraint behaviour, because its semantics differ and such a test would
prove nothing.

**AI conversation logs.** `docs/challenge.md` requires unedited logs of LLM conversations. Session
logs are retained verbatim, un-summarized and un-cleaned, as a deliverable of this project.

## Development Workflow and Quality Gates

**Order of work.** Specification, then plan, then tasks, then implementation. Implementation of a
feature does not begin before its tasks exist.

**The red-green gate.** For each task: write the test, run it, observe the expected failure,
implement the minimum that satisfies it, run it again, observe it pass. The intermediate red run
is part of the evidence, not a formality.

**The commit gate.** No commit lands with a failing or skipped suite. The full suite — units and
PostgreSQL-backed integration tests — MUST pass before a commit is made.

**The review gate.** Every change is checked against the six principles above. A reviewer, or
Claude acting as one, MUST specifically confirm: no float touches money, no state is shared
between instances, the request is one transaction with no partial outcome, every added line
answers a stated requirement, and no line rests on an assumption that was never verified or
recorded as a decision.

**Reporting.** Progress reports state what was executed and what the run returned. "Implemented"
without a passing run is not a permitted status under Principle I.

## Governance

This constitution supersedes all other practices, conventions, habits, and defaults in this
repository. Where it conflicts with a template, a generated artifact, a tool's suggestion, or
convenience, this constitution wins.

**Authority.** The project operator is the sole amending authority. Claude and any other agent
MUST NOT amend, relax, reinterpret, or carve an exception out of any principle on its own
judgment, and MUST NOT treat time pressure, a failing test, or an awkward design as grounds to do
so. When a principle appears to block correct work, the agent stops and states the conflict
rather than working around it.

**Amendment procedure.** An amendment is proposed with the exact text to change, the reason, and
the migration consequence for code and tests already written. It takes effect only on the
operator's explicit approval, and only once recorded in this file with an updated version line
and amendment date.

**Versioning policy.** Semantic versioning of governance:

- MAJOR — a principle is removed, or redefined in a way that permits what it previously forbade.
- MINOR — a principle or section is added, or its guidance is materially expanded.
- PATCH — clarification, wording, or typo fixes that change no obligation.

**Compliance review.** Compliance is verified at each commit gate and at each `/speckit-analyze`
run. A violation found in committed code is fixed before new feature work proceeds; it is not
recorded as technical debt and deferred. A violation found in a proposed change blocks that
change.

**Runtime guidance.** `CLAUDE.md` carries the day-to-day development guidance for agents working
in this repository. It elaborates this constitution and MUST NOT contradict it; where they
disagree, this file governs and `CLAUDE.md` is corrected.

**Version**: 1.1.0 | **Ratified**: 2026-11-28 | **Last Amended**: 2026-11-28
