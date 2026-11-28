# Specification Quality Checklist: Bulk Firm Payments

**Purpose**: Validate specification completeness and quality before proceeding to planning
**Created**: 2026-11-28
**Last run**: 2026-11-29, after the third clarification session (input validation at the API)
**Feature**: [spec.md](../spec.md)

## Content Quality

- [x] No implementation details (languages, frameworks, APIs)
- [x] Focused on user value and business needs
- [x] Written for non-technical stakeholders
- [x] All mandatory sections completed

## Requirement Completeness

- [x] No [NEEDS CLARIFICATION] markers remain — all three open questions were answered by the
      operator and recorded as D1, D2 and D3 in Resolved Decisions, each pointing at the
      requirements it produced.
- [x] Requirements are testable and unambiguous
- [x] Success criteria are measurable
- [x] Success criteria are technology-agnostic (no implementation details)
- [x] All acceptance scenarios are defined
- [x] Edge cases are identified
- [x] Scope is clearly bounded — Out of Scope names idempotency, authentication, reversals,
      reporting and multi-currency as excluded; FR-013b bounds payment count, FR-004b a single
      payment, FR-002a a description, FR-002c the request body.
- [x] Dependencies and assumptions identified

## Feature Readiness

- [x] All functional requirements have clear acceptance criteria — FR-001 to FR-020 and their
      lettered additions, each covered by at least one acceptance scenario across US1–US5.
- [x] User scenarios cover primary flows
- [x] Feature meets measurable outcomes defined in Success Criteria
- [x] No implementation details leak into specification

## Notes

- All 16 items pass, on the fifth run as on the second, third and fourth; no item has
  regressed.
- The first clarification session added FR-004a to FR-004c, FR-011/FR-011a, FR-013a, FR-013b,
  FR-016a, FR-018a to FR-018d, FR-019, FR-019a and FR-020.
- The second session added FR-002a to FR-002c and FR-016b/FR-016c, rewrote FR-016a, and closed
  two gaps the operator identified: no scenario covered two firms paying each other
  concurrently (now US3 scenarios 5 and 6), and `description` had no constraints at all (now
  US4 scenarios 16 to 20). The concurrency gap was a defect, not an omission — the payer-first
  lock made that interleaving deadlock by construction.
- HTTP status codes (201, 400, 422) appear in the specification because `docs/challenge.md`
  states 201 and 422 as the contract the service must honour, and the operator set 400 as the
  response for an unreadable request. They are requirements, not implementation choices, so they
  are not treated as leakage.
- **One item in D1 is derived rather than stated** and is flagged as such in the spec: the
  operator's answer covered malformed input (400), funds denial, self-payment and the empty list
  (422), but not an unknown firm identifier. It is classified as 422 by the same rule — the
  request parses and is understood, the platform will not carry it out. This is recorded in the
  spec for correction rather than left implicit. Under Principle VI it is a resolved decision on
  the record, not an assumption buried in code, but it is the operator's to overturn.
- **Content Quality, first item, is a judgment call worth naming.** The specification now
  mentions an `X-Request-ID` header, 64-bit storage width, and the 500/503 split. These are
  nearer to implementation than the rest of the document. They are kept because each was
  decided by the operator as a contract or storage obligation rather than a technique: the
  header is what a caller sends and receives, the storage width is a deliberate departure from
  the schema in `docs/challenge.md`, and the status codes are what a caller observes. No
  language, framework, library or code structure appears. Overrule this if the line should sit
  elsewhere.
- **Two bounds in the specification are derived rather than stated**, both flagged in place for
  correction: the 422 classification of an unknown firm identifier (D1), and the 128-character
  printable-ASCII limit on a caller-supplied correlation id (FR-019a).
- The third session covered input validation. It added FR-009a to FR-009f, FR-013c, SC-010 and
  SC-011, and widened FR-019 to every status. The operator's rule — no caller input may ever
  produce 500 — is FR-009b, with FR-009c requiring a named hostile-input corpus to demonstrate
  it across the whole request path rather than argue it from the validation code.
- **An unknown field is a denial, not a rejection** (FR-013c), on the operator's instruction:
  the document reads perfectly, the platform just will not act on it. The consequence is that a
  caller who misspells a field receives the same bare 422 as one who cannot afford the request,
  and can only tell them apart from the log. This is recorded here because it is the one place
  where the empty-body policy of FR-011 costs diagnosability without buying privacy — an
  unknown field discloses nothing about stored data. Reversing it would mean moving the case to
  400 under FR-009a.
- **One mechanism question is deliberately left to `/speckit-plan`**: FR-016a requires the
  ordered lock to be acquired in one statement, and whether a given database acquires row locks
  in `ORDER BY` order is a property FR-016c requires be demonstrated by a test rather than taken
  from documentation.
- Nothing in the specification now blocks `/speckit-plan`.
