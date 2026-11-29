# Feature Specification: Bulk Firm Payments

**Feature Branch**: `001-bulk-firm-payments`

**Created**: 2026-11-28

**Status**: Planned — open questions resolved (see Resolved Decisions), clarified on 2026-11-28 and
2026-11-29, and amended on 2026-11-29 to restate the 400/422 dividing line (see Clarifications,
Session 2026-11-29 — Refusal classification)

**Input**: User description: "use docs/challenge.md as source of requirements"

## Clarifications

### Session 2026-11-29 — Identifiers, description characters, JSON coverage

- Q: The identifier is stored as text rather than in a native UUID type. Does that let two firms
  hold the same UUID in different letter cases? → A: It would, and that must be prevented.
  Uniqueness, lookup and identity-within-a-request are all now case-insensitive (FR-001a). The
  consequences reach further than the index: a payer named `ABC…` paying a payee named `abc…` is a
  self-payment, and a payee named twice in different cases is one row in the lock set and one
  credit.
- Q: Should a description really reject every Unicode Cc character? → A: No — that bans tab and
  newline, which rejects legitimate multi-line descriptions. Narrowed to exactly two characters,
  each for a stated reason: **NUL**, because PostgreSQL `text` cannot store it, and **U+FFFD**, so
  that submitted garbage stays distinguishable from a deliberately written replacement character.
  Nothing else is forbidden (FR-002b).
- Q: What follows from permitting newlines in a description? → A: A description must never reach a
  log line, because a caller-controlled newline in a log is a forged log entry — the same reasoning
  FR-019a applies to the correlation id (FR-002d). And a multi-line description must be sent as an
  escaped `\n`: a raw newline inside a JSON string is invalid JSON and is answered 400, which is a
  property of JSON and not of this rule.
- Q: How much of the platform's JSON behaviour must be proven by running it? → A: All of it. Every
  JSON edge case is a mandatory, enumerated test case that MUST be executed against the running
  endpoint and MUST produce a stated status (FR-009g). None may be argued from the parser's
  documentation: the json library's own defaults have changed across versions, so what the
  installed version does is established by running it.

### Session 2026-11-29 — Refusal classification

This session supersedes two classifications decided earlier the same day and on 2026-11-28. The
superseded answers are left in place below, marked, so the reasoning that produced them is not lost.

- Q: Where exactly does the line between 400 and 422 fall? → A: **400 when the request is not in
  accordance with the contract. 422 when the request is in accordance with the contract but is
  denied by a business rule.** Conformance is measured against the published contract, so it is
  decidable by reading that document; this replaces the earlier line, which turned on whether the
  platform could *read* the request — a property of a parser rather than of the contract.
- Q: What does that change? → A: Two rules move from 422 to 400, because each is a term of the
  contract rather than a business rule:
  - **An unknown field, at either level**, is now 400 and names the offending field. The contract
    defines exactly which fields exist, so a document carrying another one does not conform and
    never reaches a business rule. Naming it discloses nothing: which fields the contract defines
    is public.
  - **An empty `payments` list** is now 400. The contract requires at least one payment, so an
    empty list is a conformance failure.
- Q: Does self-payment move too? → A: No. A document whose payee equals its payer conforms to the
  contract completely — every field present, every type and pattern correct. What refuses it is the
  platform's rule that a firm has one balance, so paying itself cannot express anything. That is a
  business rule, so it stays 422. It remains the one business rule decidable without stored data,
  and so is still decided before the transaction opens and still locks no row.
- Q: Does withholding denial reasons (FR-011) survive? → A: Yes, and it gets stronger. Every
  remaining 422 reason is a business rule, and all but self-payment depend on stored data, so the
  set that must be indistinguishable is smaller and more homogeneous. The caller-facing cost the
  specification had accepted — that an unknown field was diagnosable only from the log — is now
  removed, because an unknown field is a 400 and 400s name their cause.

### Session 2026-11-29

- Q: Should a request carrying unknown fields or duplicate keys be rejected or accepted quietly?
  → A: Rejected, but the two are classified differently. A repeated key in one object is 400:
  the document is ambiguous, so it cannot be read. An unknown field is 422: the document reads
  perfectly, the platform simply will not act on it. Unknown fields therefore become a denial
  reason and inherit the empty body of FR-011.
  **(Superseded on 2026-11-29 — see Refusal classification above. The duplicate-key half stands at
  400; the unknown-field half is now 400 as well, as a conformance failure.)**
- Q: And the remaining structural hazards? → A: A JSON root that is not an object, nesting past
  the contract's depth, trailing data after the document, and invalid UTF-8 are all 400.
- Q: Should transport-level failures use the specific HTTP status that fits each one, or
  collapse into 400? → A: Specific statuses — 404 unknown path, 405 wrong method, 415 wrong or
  missing content type, 413 oversized body refused without being fully read, 400 for everything
  readable but invalid.
- Q: When the service rejects a request with 400, what does the response body tell the caller?
  → A: A machine-readable error code, the path of the field that failed, and the rule it broke.
  The submitted value is never echoed back. Unlike a denial, no 400 cause depends on stored
  data, so naming it leaks nothing.

### Session 2026-11-28

- Q: When a request is denied, what does the response body tell the caller? → A: Nothing. Every
  denial returns a bare 422 with an empty body; the reason is written to the log only. There is
  no authentication at this point, so any reason in a response is readable by an unauthenticated
  caller and becomes a probe channel for firm existence and balances.
- Q: When the outcome is unknown, does the response hand the caller a `batch_id`? → A: No. No
  identifier of stored data leaves the service. Correlation is carried instead by an
  `X-Request-ID` header, taken from the caller's request or generated when absent, echoed on
  every response and present on every log line.
- Q: What status does an unknown outcome return? → A: 500. Not 503, because clients and proxies
  auto-retry a 503, and without idempotency a retry of a possibly-applied request pays twice.
  503 is reserved for a failure that happened before anything could have been written, where a
  retry is safe.
- Q: Should the money columns stay 32-bit `INTEGER` or widen to `BIGINT`? → A: Widen both to
  64-bit, and add a business limit of the 32-bit maximum (2,147,483,647 cents) on any single
  payment in the list, enforced at receipt. The widening removes overflow as a practical
  concern; the per-payment cap keeps one entry in a bulk request within sane bounds.
- Q: Is a payee balance overflow then ignored? → A: No. It MUST be handled explicitly and
  tested, even though FR-004a and FR-004b make it unreachable in practice, because an unhandled
  overflow would surface as a database error on the money path and be reported as an unknown
  outcome.
- Q: May a description be empty or whitespace-only, and may it contain control characters?
  → A: No to all three. A description is required, must hold at least one non-whitespace
  character, and must contain no control character. Rejected with 400 otherwise, and never
  silently trimmed, stripped or normalized: the stored text is exactly what the payer sent.
  **(The control-character half was narrowed on 2026-11-29 — see Clarifications, Session
  2026-11-29 — Description characters. Only NUL and U+FFFD are forbidden; tabs and newlines are
  legitimate content. The required-and-non-blank half stands.)**
- Q: What is the longest `description` a single payment may carry? → A: 500 characters, counted
  as Unicode characters rather than bytes so that non-ASCII text is not silently shorter.
  Rejected with 400 above that, since it is a property of the request alone.
- Q: How is lock order fixed so that A paying B while B pays A cannot deadlock? → A: One
  statement, first in the transaction, locks the payer and every payee together, ordered by
  `firms.id`. A lock cycle cannot form, so deadlock is impossible by construction rather than
  recovered from.
- Q: What is the largest number of payments a single request may contain? → A: 1,000. Rejected
  at receipt with 400 above that, since it is a property of the request alone. The cap bounds how
  long one request holds the payer's lock, and with FR-004b bounds the admissible total.
- Q: Where does a payment row's `batch_id` come from? → A: The service generates it, one per
  request, independent of the correlation id. A caller-supplied value could not guarantee that
  one `batch_id` identifies exactly one request. The log line carries both ids.
- Q: May `payments` carry a `batch_id` column beyond the challenge's schema? → A: Approved, for
  tracing a payment row back to the request that created it. It MUST be documented in the README
  as a deliberate extension of the challenge's schema.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - A firm pays everyone it owes in one request (Priority: P1)

A firm that owes money to several other firms on the platform submits a single request listing
every payment it wants to make. Its balance covers the total, so the platform moves the money:
the payer's balance goes down by the total, each payee's balance goes up by the amount addressed
to it, and every payment is recorded. The firm learns that the request was accepted.

**Why this priority**: This is the feature. Without it there is no bulk payment service, and the
alternative — paying each firm one by one — is the problem the feature exists to remove.

**Independent Test**: Seed the three firms from `docs/challenge.md`, submit the sample request,
and assert the 201 outcome and the three resulting balances ($36,748.75 / $1,700.75 /
$14,050.50). Delivers the whole value of the feature on its own.

**Acceptance Scenarios**:

1. **Given** Pinecrest holds 5,000,000 cents, Lopez 50,000 and Nair 200,000, **When** Pinecrest
   submits the sample request totalling 1,325,125 cents, **Then** the response is 201 CREATED,
   Pinecrest holds 3,674,875, Lopez 170,075, Nair 1,405,050, and three payment records exist
   naming the correct payer, payee, amount in cents and description.
2. **Given** a payer whose balance exactly equals the request total, **When** the request is
   submitted, **Then** it is accepted and the payer's balance becomes exactly zero.
3. **Given** a request containing two payments addressed to the same payee, **When** it is
   accepted, **Then** that payee is credited the sum of both and two separate payment records
   exist.
4. **Given** an amount written without decimals ("6250") and one written with a single decimal
   ("5800.5"), **When** the request is accepted, **Then** the recorded amounts are 625,000 and
   580,050 cents.

---

### User Story 2 - A firm without the funds is refused the whole request (Priority: P2)

A firm submits a bulk payment request whose total exceeds its balance. The platform refuses the
request in its entirety — it does not make the payments it could afford — and the firm learns
that the request was denied. Nothing about the firm's balance, any payee's balance, or the
payment records has changed.

**Why this priority**: The challenge states this as the thing the service verifies. A service
that paid out partially would be worse than no service, because the payer could not tell which
debts it still owed.

**Independent Test**: Seed a payer with less than the request total, submit the request, assert
the 422 outcome, then assert that every balance and the payment table are byte-for-byte what
they were before.

**Acceptance Scenarios**:

1. **Given** a payer holding 50,000 cents, **When** it submits a request totalling 50,001 cents,
   **Then** the response is 422 DENIED.
2. **Given** the request above is denied, **When** the database is inspected, **Then** the
   payer's balance is still 50,000, no payee balance changed, and no payment record was created.
3. **Given** a request of several payments where the payer could afford the first but not all,
   **When** it is denied, **Then** no payment of that request exists — not even the affordable
   one.

---

### User Story 3 - Concurrent requests never overdraw a balance (Priority: P3)

Bulk payment requests overlap in time, possibly at different instances of the service: several
from one payer, or two firms paying each other at the same moment. Each is decided against the
balance as it truly is at the moment it is decided, so a payer cannot spend the same money
twice and no balance can go negative. No overlap deadlocks, whichever firms are involved and
whichever order they are named in. Whatever the interleaving, the total money on the platform is
unchanged.

**Why this priority**: The service runs as multiple load-balanced instances, so this is not an
exotic case but the normal one. It is P3 only because it cannot be observed until P1 and P2
exist.

**Independent Test**: Seed a payer that can afford either of two requests but not both, fire
them concurrently, and assert that exactly one is accepted, one is denied, and the balance is
correct and non-negative. Separately, fire A-pays-B against B-pays-A and assert both complete
without a deadlock error.

**Acceptance Scenarios**:

1. **Given** a payer holding 100,000 cents and two concurrent requests of 100,000 cents each,
   **When** both are processed, **Then** exactly one is accepted, the other is denied, and the
   payer's balance is 0.
2. **Given** many concurrent requests against one payer, **When** all have been answered,
   **Then** the sum of all firm balances equals the sum before, and the payer's balance equals
   its starting balance minus the total of the accepted requests only.
3. **Given** any interleaving of concurrent requests, **When** the database is inspected,
   **Then** no balance is negative.
4. **Given** two concurrent requests from different payers whose payee lists overlap in reverse
   order of each other, **When** both are processed, **Then** both are answered, neither fails
   with a deadlock, and both payees hold the sum of what they were credited.
5. **Given** firm A paying firm B and firm B paying firm A, submitted concurrently, and both
   payers able to afford their own request, **When** both are processed, **Then** both are
   accepted, no deadlock error reaches either caller, and each balance equals its start minus
   what it paid plus what it received.
6. **Given** firm A paying firm B and firm B paying firm A concurrently, where only one payer
   can afford its request, **When** both are processed, **Then** the affordable one is accepted
   and the other denied, with no deadlock and no negative balance.
7. **Given** a request that names the same payee twice, **When** it is processed, **Then** that
   firm's row is locked once, and the credit applied is the sum of both payments.

---

### User Story 4 - A request the platform will not honour changes nothing (Priority: P4)

A request arrives that the platform will not act on. Either it does not accord with the contract —
not valid JSON, a missing field, a field the contract does not define, an amount that is not a
positive value with at most two decimal places, a description outside the permitted length or
content, no payments at all, more payments than the contract admits, or a payment above the
per-payment limit — or it accords with the contract perfectly and a business rule denies it: a firm
that does not exist, a firm paying itself, a payer without the funds, or a payee at the storage
ceiling. The platform distinguishes the two: a request that does not accord with the contract is
rejected as a bad request, naming the field and the rule, and a request the contract admits but a
business rule refuses is denied, saying only that it was denied — which rule was broken goes to the
log, not to the caller. Either way nothing changes.

**Why this priority**: Required for the service to be safe to expose, but it protects against
client error rather than delivering the firm's goal, so it ranks below the paying paths.

**Independent Test**: Submit each refusable shape in turn and assert the expected status, the
logged reason, and that no balance and no payment record changed.

**Acceptance Scenarios**:

1. **Given** a body that is not valid JSON, **When** it is submitted, **Then** the response is
   400 BAD REQUEST and nothing is persisted.
2. **Given** an amount of `"0"`, `"-5.00"`, `"1.005"`, `"1,200.75"`, `""` or `1200.75` as a
   number rather than a string, **When** it is submitted, **Then** the response is 400 BAD
   REQUEST and nothing is persisted.
3. **Given** a request missing `payer_firm_uuid`, `payments`, or any of a payment's three
   fields, **When** it is submitted, **Then** the response is 400 BAD REQUEST and nothing is
   persisted.
4. **Given** a request whose `payer_firm_uuid` names no firm on the platform, **When** it is
   submitted, **Then** the response is 422 DENIED with an empty body, and nothing is persisted.
5. **Given** a request where one payment's `payee_firm_uuid` names no firm on the platform,
   **When** it is submitted, **Then** the whole request is denied — including the payments whose
   payees do exist — and nothing is persisted.
6. **Given** a request where one payment's `payee_firm_uuid` equals the `payer_firm_uuid`,
   **When** it is submitted, **Then** the whole request is denied, and nothing is persisted —
   including the payments addressed to other firms.
7. **Given** a request whose `payments` list is empty, **When** it is submitted, **Then** the
   response is 400 BAD REQUEST naming `payments` and the at-least-one rule, and nothing is
   persisted.
8. **Given** any two denials with different causes, **When** their responses are compared,
   **Then** they are indistinguishable — same status, same empty body.
9. **Given** any denial, **When** the log is read, **Then** it carries one entry naming which of
   the denial reasons applied, and the corresponding per-reason counter has advanced.
10. **Given** a payment of `"21474836.48"` — one cent above the per-payment limit — **When** it
    is submitted, **Then** the response is 400 BAD REQUEST, no balance was read, and nothing is
    persisted.
11. **Given** a request carrying 1,001 payments, **When** it is submitted, **Then** the response
    is 400 BAD REQUEST, no balance was read, and nothing is persisted; **and given** one of
    exactly 1,000, **Then** it is processed normally.
12. **Given** a payee seeded with a balance one cent below the 64-bit maximum and a request that
    would credit it two cents, **When** it is submitted, **Then** the whole request is denied
    with 422, the denial reason is logged as a storage-ceiling denial, nothing is persisted, and
    no database error occurred.
13. **Given** a request carrying `X-Request-ID: abc-123`, **When** any of 201, 400, 422, 500 or
    503 is answered, **Then** the response carries that same id and the log lines for the
    request carry it too.
14. **Given** a request whose `X-Request-ID` is 200 characters long, or contains a newline,
    **When** it is submitted, **Then** the echoed id is a generated one rather than the
    caller's, and no log line is split by the caller's value.
15. **Given** a request carrying no `X-Request-ID`, **When** it is answered, **Then** the
    response carries a generated id.
16. **Given** a description of 501 characters, **When** it is submitted, **Then** the response
    is 400 BAD REQUEST and nothing is persisted; **and given** one of exactly 500 characters,
    **Then** the request is processed and the description is stored unchanged.
17. **Given** a description of 500 non-ASCII characters whose UTF-8 encoding is far longer than
    500 bytes, **When** it is submitted, **Then** it is accepted, proving the limit counts
    characters and not bytes.
18. **Given** a description that is `""`, or `"   "`, **When** it is submitted, **Then** the
    response is 400 BAD REQUEST and nothing is persisted.
19. **Given** a description containing an escaped newline or tab, **When** it is submitted,
    **Then** it is accepted and the description is stored with those characters intact — a
    multi-line description is legitimate content; **and given** one containing `\u0000` or
    U+FFFD, **Then** the response is 400 BAD REQUEST and nothing is persisted — the description
    is not accepted with the forbidden character removed.
19a. **Given** a description of 500 code points supplied as 500 surrogate escape pairs — 1,000
    UTF-16 units and 2,000 bytes — **When** it is submitted, **Then** it is accepted, proving the
    500-character limit counts code points.
20. **Given** an accepted description with leading and trailing spaces around real text, **When**
    the payment row is read back, **Then** the stored description still carries those spaces.
21. **Given** a request to an unrecognised path, **When** it is submitted, **Then** the response
    is 404 and carries the correlation id.
22. **Given** a GET or PUT to the bulk payment endpoint, **When** it is submitted, **Then** the
    response is 405 and names the methods the endpoint accepts.
23. **Given** a well-formed body sent with no `Content-Type`, or with `text/plain`, **When** it
    is submitted, **Then** the response is 415 and nothing is persisted.
24. **Given** a body larger than 4 MiB, **When** it is submitted, **Then** the response is 413,
    the body is not read to its end, and nothing is persisted.
25. **Given** a body whose root is an array or a bare string, or which nests deeper than the
    contract's shape, or which carries trailing data after the document, or which contains
    invalid UTF-8, **When** each is submitted, **Then** the response is 400 and nothing is
    persisted.
26. **Given** a payment object carrying `"amount"` twice, **When** it is submitted, **Then** the
    response is 400 — the platform does not pick one of the two values.
27. **Given** a request carrying `"currency": "EUR"` beside the defined fields, or an unknown
    field inside a payment, **When** it is submitted, **Then** the response is 400 BAD REQUEST
    naming the offending field and the rule that the contract defines no such field, and nothing
    is persisted — the field is never accepted and ignored.
28. **Given** an unknown-field rejection, **When** the database is inspected, **Then** no row was
    locked and no connection was used to read stored data; **and given** a self-payment denial —
    the one business rule needing no stored data — **Then** the same holds, and its response is
    indistinguishable from an insufficient-funds denial.
29. **Given** every body in the hostile-input corpus of FR-009c in turn, **When** each is
    submitted, **Then** no response is 500 and every response carries a correlation id.
30. **Given** every JSON edge case enumerated in FR-009g in turn, **When** each is submitted
    against the running endpoint, **Then** each produces the status FR-009g states for it, and
    nothing is persisted for any case FR-009g answers 400.
31. **Given** a firm seeded with the identifier `3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41`, **When** a
    request names it as payer in upper case, **Then** the firm is found and the request is decided
    on its real balance rather than denied as unknown.
32. **Given** a request whose `payer_firm_uuid` and one `payee_firm_uuid` are the same UUID in
    different cases, **When** it is submitted, **Then** the whole request is denied as a
    self-payment (FR-012).
33. **Given** a request naming one payee twice in different cases, **When** it is accepted,
    **Then** that firm's row is locked once, it is credited the sum of both payments, and two
    separate payment records exist.
34. **Given** an attempt to seed two firms whose identifiers differ only in case, **When** it is
    applied, **Then** the database refuses it.

---

### User Story 5 - An indeterminate outcome is reported as indeterminate (Priority: P5)

A request is interrupted at the moment its outcome is being committed — the connection is lost,
the commit times out — so the platform genuinely does not know whether the payments were made.
It says so, distinguishing that case from one where it knows nothing was written and a retry is
safe. Because the database is the thing most likely to be unavailable, the platform marks the
unknown outcome outside the database, and every payment row carries the id of the request that
created it, so the true outcome can be established afterwards.

**Why this priority**: It is the one remaining way the platform could lie about money. It ranks
last because it requires fault injection to observe and the paying paths must exist first.

**Independent Test**: Force a failure at commit time, assert the response is 500, assert the log
and counter carry the marker without any database write having been needed, and assert the
database is internally consistent either way.

**Acceptance Scenarios**:

1. **Given** a request whose transaction fails at commit time with an ambiguous error, **When**
   the caller is answered, **Then** the response is 500 and carries the request's correlation id.
2. **Given** that answer was given, **When** the log and counters are inspected, **Then** an
   indeterminate-outcome entry carries that correlation id and the dedicated counter has
   advanced.
3. **Given** the database is entirely unreachable at the moment the outcome becomes unknown,
   **When** the marker is recorded, **Then** recording it succeeds, because it requires no
   database write.
4. **Given** a request that failed before any write could have occurred — no connection
   available, or a definite rollback — **When** the caller is answered, **Then** the response is
   503 rather than 500, and the log says a retry is safe.
5. **Given** an indeterminate outcome, **When** the database is inspected, **Then** either every
   payment row of that request is present or none is — never part of it — and the rows present
   are found together by their shared `batch_id`.

---

### Edge Cases

- **Payer's balance exactly equals the total.** Accepted; the balance becomes zero. Covered by
  US1 scenario 2.
- **Several payments to one payee in one request.** Allowed — the sample request in
  `docs/challenge.md` does this. Credits are summed; records stay separate. Covered by US1
  scenario 3.
- **Payer also appears as a payee.** The whole request is denied — a firm has one balance, so
  paying itself cannot express anything. Covered by US4 scenario 6 and FR-012.
- **`payments` is an empty list.** Rejected 400; at least one payment is a term of the contract.
  Covered by US4 scenario 7 and FR-013.
- **Amount with more than two decimal places** (e.g. `"1.005"`). Rejected as a bad request;
  never rounded to fit. Covered by US4 scenario 2.
- **Amount that is not exactly representable as a binary fraction** (e.g. `"0.10"`, `"1200.75"`).
  Must convert to exactly 10 and 120,075 cents. Covered by US1 scenario 1 and FR-004.
- **More than 1,000 payments in one request.** Rejected at receipt as 400. Covered by US4
  scenario 11 and FR-013b.
- **An unknown field anywhere in the request.** The whole request is rejected 400, naming the
  field, never accepted with the field ignored. Covered by US4 scenarios 27 and 28 and FR-013c.
- **The same key twice in one object.** Rejected 400, because first-wins and last-wins parsers
  would read different amounts. Covered by US4 scenario 26 and FR-009f.
- **A request that fails before its body is read** — unknown path, wrong method, wrong content
  type, oversized body. Answered 404, 405, 415 or 413 respectively, never 400 and never 500.
  Covered by US4 scenarios 21 to 24 and FR-009d.
- **A description longer than 500 characters.** Rejected at receipt as 400. Covered by US4
  scenario 16 and FR-002a.
- **An empty or whitespace-only description.** Rejected at receipt as 400, never cleaned up to fit.
  A description of only newlines and tabs is whitespace-only and so rejected on that ground.
  Covered by US4 scenario 18 and FR-002b.
- **A description carrying a newline or a tab.** Accepted and stored intact — a multi-line
  description is legitimate. It must be sent as an escaped `\n` or `\t`, because a raw newline
  inside a JSON string is invalid JSON. Covered by US4 scenario 19 and FR-002b.
- **A description carrying NUL or U+FFFD.** Rejected at receipt as 400 — NUL because PostgreSQL
  `text` cannot store it, U+FFFD so its presence in the data never has two possible explanations.
  These are the only two forbidden characters. Covered by US4 scenario 19 and FR-002b.
- **Two firms whose identifiers differ only in case.** Impossible — uniqueness is enforced
  case-insensitively, so the database refuses the second. Covered by US4 scenario 34 and FR-001a.
- **An identifier supplied in a different case from the stored one.** Matches the firm it names;
  an existing firm is never reported as unknown over letter case. Covered by US4 scenarios 31 to
  33 and FR-001a.
- **A single payment above the business limit** of 2,147,483,647 cents. Rejected at receipt as
  400, before any balance is read. Covered by US4 scenario 10 and FR-004b.
- **A payee already holding close to the 64-bit maximum.** The whole request is denied rather
  than allowed to overflow the column at commit. Unreachable while FR-004b holds, but specified
  and tested. Covered by US4 scenario 12 and FR-013a.
- **Unknown firm identifier among otherwise valid payments.** Whole request denied. Covered by
  US4 scenario 5.
- **Two concurrent requests, each affordable alone.** Exactly one succeeds. Covered by US3.
- **Two firms paying each other at the same moment.** Both complete; no deadlock, because the
  payer's row is locked in the same ordered statement as the payees' rather than before them.
  Covered by US3 scenarios 5 and 6 and FR-016a.
- **Duplicate submission of the same request.** Treated as two independent requests; both are
  applied if the payer can afford both. Deduplication and idempotency are explicitly out of
  scope (see Out of Scope).

## Requirements *(mandatory)*

### Functional Requirements

**Accepting a request**

- **FR-001**: The platform MUST accept a bulk payment request identifying one paying firm by its
  public identifier and carrying a list of payments, each with an amount, a payee firm's public
  identifier, and a description.
- **FR-001a**: A firm's public identifier is a UUID, whose canonical textual form permits either
  hexadecimal case and whose equality is therefore case-insensitive. Because the platform stores
  the identifier as text rather than in a native UUID type, every comparison of one MUST be
  case-insensitive, and the platform MUST enforce this in three places:
  - **Uniqueness.** No two firms may hold identifiers differing only in case. A plain unique index
    on the stored text would admit `3F1C9A2E-…` alongside `3f1c9a2e-…` as two firms sharing one
    public identity, which would make a payment's destination ambiguous.
  - **Lookup.** A caller supplying an identifier in a different case from the stored one MUST reach
    the firm it names. Otherwise an existing firm is reported as unknown — a denial the caller
    cannot distinguish from any other (FR-011), and so an unexplainable failure.
  - **Identity within one request.** Two identifiers differing only in case are the same firm for
    every purpose: the self-payment check of FR-012, the distinct lock set of FR-016b, and the
    per-payee credit sum. A request in which the payer is named `ABC…` and a payee `abc…` is a
    self-payment and MUST be denied.

  The identifier is stored exactly as supplied in the seed data; this requirement constrains
  comparison, not storage.
- **FR-002**: The platform MUST interpret each amount as US dollars written as a string with at
  most two optional decimal places.
- **FR-002a**: A payment's `description` MUST NOT exceed 500 characters, counted as Unicode
  characters and not bytes, so that a description in a non-Latin script is not silently shorter
  than one in ASCII. The platform MUST reject a longer one at receipt with 400. "Character" means
  one Unicode code point. A character outside the Basic Multilingual Plane, which a JSON document
  may carry as a surrogate escape pair, counts as **one** character and not two.
- **FR-002b**: A `description` MUST contain at least one non-whitespace character, and MUST NOT
  contain either of exactly two forbidden characters:
  - **U+0000 NUL**, because PostgreSQL `text` cannot store it. Admitting it would turn caller
    input into a database error on the money path, which FR-009b forbids.
  - **U+FFFD REPLACEMENT CHARACTER**, so that the stored text never contains the one character
    that would otherwise be ambiguous evidence of a lossy decode somewhere in the path. If U+FFFD
    is never storable, its presence in the data always means something went wrong rather than
    possibly meaning a caller typed it.

  **Nothing else is forbidden.** Tabs and newlines are legitimate content — a description may be
  multi-line — and are stored as sent. *(Amended 2026-11-29: this rule previously banned the whole
  of Unicode general category Cc, which rejected legitimate multi-line descriptions. Narrowed to
  the two characters above, each for a stated reason.)*

  The platform MUST reject a request violating any of these rules at receipt with 400, and MUST NOT
  strip, trim, normalize or otherwise alter a description to make it acceptable. An accepted
  description MUST be stored byte-for-byte as it arrived, because it is the only record of what
  a movement of money was for, and a stored value that differs from the submitted one
  misrepresents it.
- **FR-002d**: Because a description may now contain a newline or a tab, no description may ever be
  written into a log line, and no log line may be assembled by interpolating one. The reasoning of
  FR-019a applies with equal force here: a value a caller controls that reaches a log unescaped
  lets that caller forge log entries. Descriptions are not part of any log line this platform
  emits.
- **FR-002c**: The field limits of FR-002a and FR-013b bound how much description text one request
  may carry: 1,000 payments each holding at most 500 code points. How many bytes that occupies on
  the wire depends on how the code points are encoded — about 2 MB at four bytes each, and roughly
  6.1 MB where each arrives as an escaped surrogate pair at twelve bytes — so these limits yield a
  range and not a ceiling. The ceiling is set separately by FR-009e, independently of these limits,
  and a body above it is refused whatever the field limits would otherwise admit. Both facts MUST
  be stated in the README as caller-observable constraints (FR-020). *(Amended 2026-11-30: this
  requirement previously gave the ~2 MB figure as the maximum body the platform would admit and
  stated that no separate body-size limit was specified. Both were wrong — four bytes per character
  is the cheapest encoding and so a lower bound on a maximal request, not a maximum, and FR-009e
  does specify a separate ceiling. See FR-009e for the consequence.)*
- **FR-003**: The platform MUST reject a request whose amount is not a positive value with at
  most two decimal places, and MUST NOT round, truncate or otherwise adjust an amount to make it
  acceptable.
- **FR-004**: The platform MUST convert each amount to a whole number of cents exactly, with no
  loss of precision, and MUST hold, compare, sum and store every monetary value as a whole number
  of cents.
- **FR-004a**: `balance_cents` and `amount_cents` MUST be stored as 64-bit integers, widening
  the `INTEGER` of `docs/challenge.md`, so that no sum the platform can legitimately produce
  approaches the storage ceiling. The widening MUST be documented as a deliberate deviation
  (FR-020).
- **FR-004b**: A single payment MUST NOT exceed 2,147,483,647 cents ($21,474,836.47). This is a
  business limit, not a storage limit: it bounds what one payment in a bulk request may be, and
  the platform MUST reject a request containing a larger amount at receipt, before any balance
  is read. A rejection on this ground is 400, since it is a property of the request alone.
- **FR-004c**: The maximum request total the platform will admit is the per-payment limit of
  FR-004b multiplied by the per-request payment limit of FR-013b: 2,147,483,647,000 cents, which
  is below the 64-bit storage ceiling of 9,223,372,036,854,775,807 by more than six orders of
  magnitude. An admitted request's total therefore cannot overflow when summed or debited. This
  bound MUST be asserted by a test rather than assumed from the arithmetic.

**Deciding a request**

- **FR-005**: The platform MUST compare the sum of all payment amounts in the request against the
  paying firm's balance at the moment of decision.
- **FR-006**: When the balance is lower than the total, the platform MUST deny the entire request
  and MUST make no payment from it.
- **FR-007**: When the balance is at least the total, the platform MUST debit the payer by the
  total, credit each payee by the amount addressed to it, and record every payment with its
  payer, payee, amount in cents and description.
- **FR-008**: The platform MUST answer an accepted request with 201 CREATED.
- **FR-009**: The platform MUST answer 400 BAD REQUEST, and MUST change no balance, lock no row and
  record no payment, when a request is not in accordance with the contract: the body is not valid
  JSON, a required field is absent, a field holds the wrong type, **a field the contract does not
  define is present (FR-013c)**, an amount violates FR-003, a payment exceeds the per-payment limit
  of FR-004b, a description exceeds the 500-character limit of FR-002a, a description is empty,
  whitespace-only or carries a forbidden character (FR-002b), **the payment list is empty
  (FR-013)**,
  the list exceeds the 1,000-payment limit of FR-013b, or the body cannot be read unambiguously
  (FR-009f). Every one of these is a property of the request measured against the contract,
  decidable before any balance is read and before any connection is obtained.
- **FR-009a**: A 400 response MUST carry a machine-readable error code, the path of the field
  that failed (for example `payments[3].amount`), and the rule that was broken. It MUST NOT echo
  the submitted value back. Every 400 cause is a mismatch between the caller's own request and the
  published contract, so naming it discloses nothing about stored data — what the contract defines
  is public — and the reasoning behind FR-011 does not apply.
- **FR-009b**: No caller input may produce 500. Whatever a caller sends — malformed, truncated,
  hostile, or merely unexpected — the platform MUST answer with a status it chose deliberately,
  never with an unhandled error. 500 is reserved exclusively for the indeterminate outcome of
  FR-018, and that reservation is what makes a 500 meaningful: it says the money is in doubt. A
  500 produced by a parser or a framework's default error handler would make the one status that
  matters indistinguishable from noise.
- **FR-009c**: FR-009b MUST be verified by execution against a corpus of hostile and malformed
  bodies, asserting that no response in the corpus is 500. The corpus MUST include at minimum:
  an empty body, a truncated JSON document, invalid UTF-8 byte sequences, a deeply nested
  structure, a number too large to represent, a body exceeding the admissible size, and the
  wrong value type in each field of the request. The guarantee is a property of the whole
  request path including the framework, so it MUST NOT be argued from the validation code alone.
  FR-009g enumerates the JSON-level members of this corpus as mandatory cases in their own right.
- **FR-009g**: **Every JSON edge case below is a mandatory test case.** Each MUST be executed
  against the running endpoint, and each MUST produce the stated status. None may be argued from
  the parser's documentation or from the validation code: the platform's behaviour on a malformed
  or surprising document is a property of the whole request path, and the json library's own
  defaults have changed across versions, so what the installed version does is established by
  running it. A case that is described but not executed does not satisfy this requirement.

  **Not a readable document — 400:**
  - an empty body, and a body of whitespace only;
  - a truncated document (`{"payer_firm_uuid":`), and an unterminated string;
  - trailing data after the document (`{} garbage`, and two concatenated documents `{}{}`);
  - a root that is not an object: an array, a bare string, a number, `true`, `null`;
  - the same key twice in one object — at the root, and inside a payment object — with differing
    values and with identical values;
  - nesting deeper than the contract's own shape;
  - invalid UTF-8: a lone continuation byte, a truncated multi-byte sequence, an overlong encoding,
    and a byte sequence encoding a surrogate;
  - a UTF-8 byte-order mark before the document;
  - a body encoded as UTF-16 or UTF-32;
  - an unpaired surrogate escape (`"\uD800"`);
  - a raw, unescaped control byte inside a string literal, and a raw unescaped newline inside one —
    both make the document invalid JSON regardless of FR-002b permitting newlines *as content*, so
    a multi-line description MUST be sent as an escaped `\n`;
  - JSON that is not JSON: `//` comments, single-quoted strings, unquoted keys, a trailing comma,
    and the literals `NaN` and `Infinity`;
  - a number too large to represent (`1e400`), and an amount sent as a JSON number rather than a
    string;
  - `payments` sent as an object rather than an array;
  - a `description` containing `\u0000`, which is how a NUL reaches the platform through valid
    JSON (FR-002b);
  - a `description` containing U+FFFD, however encoded (FR-002b).

  **A readable document the contract admits — must be accepted:**
  - a `description` carrying escaped newlines and tabs, stored with them intact (FR-002b);
  - a `description` of 500 code points supplied as 500 surrogate escape pairs, proving the limit
    counts code points and not UTF-16 units or bytes (FR-002a);
  - a `description` whose characters are supplied as `\u` escapes of ordinary ASCII, stored as the
    characters they denote.

  **A field the contract does not define — 400 (FR-013c):** an unknown key at the root, and an
  unknown key inside a payment object.
- **FR-009f**: The platform MUST answer 400 for a body that is well-formed enough to reach the
  parser but cannot be read unambiguously as a bulk payment request:
  - an object carrying the same key twice, because first-wins and last-wins parsers would read
    different amounts from the same document and the platform MUST NOT pick one silently;
  - a JSON root that is not an object;
  - nesting deeper than the request's own shape, which is an object holding an array of objects
    holding scalars;
  - trailing data after the end of the JSON document;
  - bytes that are not valid UTF-8.
- **FR-009d**: A request that fails before its body can be interpreted MUST be answered with the
  status that fits the failure, each decided deliberately and none of them 500:
  - an unrecognised path: 404 NOT FOUND;
  - a method the endpoint does not accept: 405 METHOD NOT ALLOWED, carrying the methods it does;
  - a missing `Content-Type`, or one that is not JSON: 415 UNSUPPORTED MEDIA TYPE;
  - a body larger than the admissible size: 413 CONTENT TOO LARGE, refused without reading the
    body to its end, so that an oversized body costs the platform no more than its first bytes.
  None of these changes a balance or records a payment, and each carries the correlation id of
  FR-019.
- **FR-009e**: The admissible body size is 4 MiB. A body above it MUST be refused with 413 under
  FR-009d, before any field is examined and without the body being read to its end. This ceiling
  is **independent** of the field limits: it is not derived from them and it does not accommodate
  their worst case. A request satisfying FR-002a, FR-004b and FR-013b simultaneously is therefore
  not admissible by that fact alone — 1,000 payments each carrying 500 non-BMP code points occupies
  roughly 6.1 MB, because a code point written as an escaped surrogate pair costs twelve bytes and
  not the four FR-002c assumed. Such a request is refused by the size gate, and that is the
  intended behaviour rather than a defect: satisfying one limit is no guarantee of satisfying
  another. FR-020 requires the four limits stated in the README as independent constraints, and
  this case MUST be asserted by a test rather than reasoned about.
  *(Amended 2026-11-30: this requirement previously guaranteed that no request the platform would
  otherwise accept is refused by the size gate. That guarantee was false — it rested on FR-002c's
  four-bytes-per-character estimate — and is replaced by the independence stated above.)*
  *(The exact figure is derived, not stated by the operator. Change it if a different ceiling is
  wanted; raising it above about 6.2 MB would make every request at the field limits admissible,
  which the operator has not asked for.)*
- **FR-010**: The platform MUST answer 422 DENIED, and MUST change no balance and record no
  payment, when a request is in accordance with the contract but a business rule denies it. The
  reasons are exactly: the payer's balance is below the total (FR-006); a named firm does not exist
  on the platform; the payer is also a payee (FR-012); a payee's resulting balance would exceed the
  storage ceiling (FR-013a). A request that does not accord with the contract never reaches these
  rules — it is answered 400 under FR-009.
- **FR-011**: A 422 response MUST carry an empty body, and two denials with different reasons
  MUST be indistinguishable to the caller — same status, same empty body, same headers apart
  from the correlation header of FR-019, whose value depends on the request and never on the
  reason. No identifier of stored data may leave the service in any response.
- **FR-011a**: The platform MUST record the reason for every denial in its log, identified by
  the correlation id of FR-019, and MUST increment a counter for that reason. The log and the
  counters are the only place a denial reason appears.
- **FR-012**: The platform MUST deny the entire request when any payment's payee is the payer
  itself. A firm has exactly one balance, so a payment to itself cannot express anything.
- **FR-013**: The platform MUST reject a request carrying no payments with 400, naming `payments`
  and the rule. At least one payment is required, which is a term of the contract rather than a
  business rule, so an empty list is a conformance failure. *(Amended 2026-11-29: previously a 422
  denial. The intent of Resolved Decision D3 is unchanged — an empty list must not be answered 201
  for nothing created — only its refusal class.)*
- **FR-013a**: The platform MUST deny the whole request when crediting a payee would take its
  `balance_cents` above the 64-bit storage maximum. The check happens against the balance as
  read in the transaction, so it is a denial and not a receipt-time rejection. FR-004a and
  FR-004b together make this unreachable in practice; it is specified and tested anyway, because
  an unhandled overflow on the money path would surface as a database error at commit and be
  reported as an unknown outcome. A foreseeable condition MUST NOT reach the caller as an
  unknown outcome.
- **FR-013c**: The platform MUST reject a request carrying any field the contract does not define,
  at either level, with 400, naming the offending field and the rule. The contract defines exactly
  which fields exist, so such a document is not in accordance with it. Accepting it and ignoring
  the field is prohibited: a caller that sends `"currency": "EUR"` and receives 201 would believe
  the platform honoured an instruction it never read. The check needs no stored data, so it MUST be
  decided before the transaction opens and before any row is locked. Naming the field discloses
  nothing, because which fields the contract defines is public. *(Amended 2026-11-29: previously a
  422 denial with the reason available only in the log.)*
- **FR-013b**: A request MUST NOT contain more than 1,000 payments. The platform MUST reject a
  larger request at receipt with 400, before any balance is read. The cap bounds how long one
  request holds the payer's lock against every other request from that payer, and together with
  FR-004b bounds the admissible total (FR-004c).

**Integrity**

- **FR-014**: The platform MUST apply a request in full or not at all. There MUST be no observable
  state in which some payments of one request exist and others do not, or in which a payer was
  debited without every payee being credited.
- **FR-015**: The platform MUST produce the same outcome for a request regardless of which
  instance serves it, and MUST NOT rely on anything one instance remembers between requests.
- **FR-016**: The platform MUST NOT allow a firm's balance to become negative under any
  interleaving of concurrent requests.
- **FR-016a**: Concurrent requests MUST NOT deadlock, and the platform MUST make a lock cycle
  impossible to form rather than recover from one. A single statement, the first in the
  transaction, MUST lock the payer's row and every payee's row together, ordered by `firms.id`.
  The payer's balance MUST be read from that locked set, not by an earlier unlocked read.
  Because every transaction acquires its rows in the same global order, no two requests can hold
  rows the other needs.
- **FR-016b**: The lock set is the distinct firms named by the request. A payee appearing twice
  contributes one row (US1 scenario 3), and the payer never appears among the payees because
  FR-012 denies that request before the transaction opens.
- **FR-016c**: FR-016a MUST be verified by execution, not argued from the design. The suite MUST
  include concurrent requests in which two firms pay each other, and concurrent requests whose
  payee sets overlap in opposite orders, and MUST assert that no deadlock error reaches any
  caller and that every balance is exact afterwards.
- **FR-017**: The platform MUST NOT create or destroy money: for every accepted request, the
  total debited equals the total credited; for every denied or rejected request, nothing moves.
- **FR-018**: When the outcome of a request is genuinely indeterminate — the commit times out,
  the connection is lost mid-commit, the driver reports an ambiguous error — the platform MUST
  answer 500 and MUST NOT answer 201, 400, 422 or 503.
- **FR-018a**: The platform MUST mark an indeterminate outcome without writing to the database.
  The marker is a log entry carrying the correlation id of FR-019 and an increment of a dedicated
  counter. A database write MUST NOT be the means of recording it, because the database being
  unreachable is the expected cause of the outcome being unknown in the first place.
- **FR-018b**: The platform MUST answer 503 when it establishes that a request failed before any
  write could have occurred — no connection could be obtained, or the database reported a
  definite rollback — so that a retry is safe. The platform MUST NOT answer 503 when it cannot
  establish that nothing was written; that case is FR-018.
- **FR-018c**: Every `payments` row MUST carry the `batch_id` of the request that created it, so
  that after an indeterminate outcome the rows of one request can be found together and the true
  outcome established from the database. All rows of one request share one `batch_id`; rows of
  different requests never do.
- **FR-018d**: The platform MUST generate each `batch_id` itself, one per request, independently
  of the correlation id of FR-019. A caller MUST NOT be able to set, influence or collide a
  `batch_id`, because FR-018c's guarantee — one `batch_id` identifies exactly one request —
  cannot hold for a value a caller controls. The log entry for a request MUST carry both ids, so
  a caller's correlation id leads to its `batch_id` in one lookup.

**Correlation and observability**

- **FR-019**: The platform MUST adopt the caller's `X-Request-ID` header as the correlation id
  for the request, and MUST generate one when the header is absent. It MUST echo that id on
  every response without exception — 201, 400, 404, 405, 413, 415, 422, 500 and 503, and any
  status added later — and MUST include it on every log line
  and in the indeterminate-outcome marker, so a caller's report can be matched to what the log
  says happened.
- **FR-019a**: A caller-supplied correlation id is untrusted input. The platform MUST replace
  one longer than 128 characters, or containing any character outside printable ASCII, with a
  generated id, because the value is echoed into a response header and written into log lines,
  where a newline would let a caller forge log entries. *(The 128-character bound and the
  printable-ASCII set are derived, not stated by the operator — they are the narrowest limits
  that accommodate a UUID and common trace-id formats. Change them if a different bound is
  wanted.)*
- **FR-020**: The README MUST document every deliberate departure from the schema in
  `docs/challenge.md` — the added `batch_id` column and the widening of `balance_cents` and
  `amount_cents` to 64-bit — stating why each exists. It MUST also state that an unknown outcome
  is resolved by reconciling `batch_id` against the payer's balance rather than by retrying, and
  state the per-payment business limit of FR-004b and the 1,000-payment limit of FR-013b as
  caller-observable constraints.

### Key Entities

- **Firm**: A practice on the platform. Has an internal identifier, a name, a balance held as a
  whole number of US cents in a 64-bit integer, and a public identifier used in requests. The
  public identifier is a UUID held as text, unique and compared case-insensitively (FR-001a). The
  internal identifier also fixes the global lock order of FR-016a.
- **Payment**: One settled transfer from one firm to another, recorded only when a request is
  accepted. Has an identifier, the paying firm, the receiving firm, an amount in whole cents, a
  description of at most 500 code points which may be multi-line, and the `batch_id` of the
  request that created it.
  `batch_id` is generated by the service, never by the caller, extends the schema in
  `docs/challenge.md`, and is documented as such (FR-020).
- **Bulk payment request**: One paying firm and an ordered list of intended payments. Decided as
  a single unit: wholly applied, wholly denied, or wholly rejected. Not itself stored (see Out of
  Scope); its only persistent trace is the `batch_id` shared by the payment rows it created.
- **Correlation id**: The value of the caller's `X-Request-ID`, or one generated when it is
  absent. Echoed on every response and present on every log line. Carries no information about
  stored data, so it may leave the service.
- **Indeterminate-outcome marker**: A log entry and a counter increment, outside the database,
  stating that one request's outcome could not be determined. Deliberately not a database row —
  see FR-018a.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A paying firm settles any number of debts in one request and learns the single
  outcome of that request — applied, denied, or unknown — from one answer.
- **SC-002**: The sample request in `docs/challenge.md`, run against the seeded firms, produces
  the stated balances of $36,748.75, $1,700.75 and $14,050.50 exactly, with no cent lost or
  invented.
- **SC-003**: Across every automated scenario, including concurrent ones, the sum of all firm
  balances before equals the sum after plus nothing — money is neither created nor destroyed, in
  any run, ever.
- **SC-004**: After a denied or rejected request, the platform's records are indistinguishable
  from their state before the request arrived.
- **SC-005**: With many requests against one payer arriving at once, no balance ever goes
  negative and the number of accepted requests never exceeds what the starting balance could
  fund.
- **SC-006**: Every monetary value a caller can supply, including values that cannot be
  represented exactly as binary fractions, is recorded to the exact cent.
- **SC-007**: A request whose outcome the platform cannot determine is never reported as applied
  or denied, is always traceable afterwards by its correlation id, and is distinguishable from a
  failure that is safe to retry.
- **SC-007a**: An unknown outcome is still recorded when the database is completely unreachable.
- **SC-008**: A caller cannot learn from the platform's responses whether a given firm exists or
  what any firm holds. Every denial looks the same from outside, so no sequence of requests
  narrows a balance down.
- **SC-009**: No amount a caller can send, however large, causes a stored value to overflow or a
  database error on the money path. Every such amount is answered by a rejection or a denial.
- **SC-010**: No input a caller can construct causes the service to answer 500. A 500 means one
  thing only: the platform does not know whether a request's payments were made.
- **SC-010a**: Every JSON edge case enumerated in FR-009g has been executed against the running
  endpoint and produced the stated status. The platform's handling of malformed, ambiguous and
  surprising JSON is demonstrated rather than asserted.
- **SC-010b**: Letter case in a firm's public identifier never changes an outcome. The same request
  decided twice, once with identifiers upper-cased, produces the same result both times.
- **SC-011**: A caller that receives a 400 can tell from the response which field was wrong and
  which rule it broke, without a support request — including the case of a field the contract does
  not define (FR-013c), which names the offending field. A denial tells it nothing, by design,
  because every denial reason is a business rule and all but self-payment turn on stored data.

## Assumptions

- **Amounts are US dollars; there is no currency field.** `docs/challenge.md` describes balances
  and amounts in US cents and dollars only.
- **A request names exactly one paying firm.** The challenge titles the feature "bulk payment
  requests from a single firm".
- **Repeated payees within one request are intentional.** The sample request pays Nair twice, so
  this is allowed rather than an error.
- **There is no authentication at this point.** `docs/challenge.md` says nothing about who may
  submit a request on a firm's behalf, and building one is out of scope, so the platform treats
  every caller as unauthenticated and untrusted. This is why FR-011 withholds denial reasons: an
  unauthenticated caller must not be able to learn from responses which firms exist or what they
  hold. Any later addition of authentication may revisit that, but not before.
- **The firms in a request already exist.** The platform never creates a firm.
- **Balances are bounded by 64-bit storage, and a single payment by a business limit.** The
  challenge writes both columns as `INTEGER` and states no ceiling; FR-004a widens the storage
  to 64 bits and FR-004b caps one payment at the 32-bit maximum. A payee balance overflow is
  therefore unreachable in practice but is still specified and tested (FR-013a), not assumed
  away.
- **Descriptions are bounded free text, and may be multi-line.** The challenge constrains neither
  length nor content; FR-002a caps a description at 500 Unicode code points and FR-002b requires at
  least one non-whitespace character and forbids exactly two characters — NUL, which PostgreSQL
  `text` cannot store, and U+FFFD, so that its presence in the data is never ambiguous. Tabs and
  newlines are permitted content. Within those bounds the text is stored exactly as given, never
  trimmed or normalized. The original assumption that descriptions are unconstrained free text no
  longer holds.
- **The platform's records are the only authority on what happened.** There is no external ledger
  to reconcile against.

## Out of Scope

- **Idempotency and duplicate-submission handling.** Explicitly withdrawn by the operator. A
  repeated request is a second request, and a caller that retries after an unknown outcome may
  pay twice. This is an accepted property of this scope, not an unstated gap.
- **Authentication and authorisation** of the caller.
- **Firm creation, balance top-up, withdrawal, or any money movement other than firm-to-firm
  bulk payment.**
- **Reversal, refund, cancellation or amendment** of a payment once recorded.
- **Listing, searching or reporting** on payments or balances.
- **Storing the bulk payment request itself** as an entity with a status. Only the resulting
  payments and, where applicable, the indeterminate-outcome record are retained.
- **Multi-currency support.**
- **Rate limiting and quotas.** FR-013 sets a minimum of one payment per request and FR-013b a
  maximum of 1,000, but nothing limits how many requests a caller may send, which matters more
  now that denials are silent (FR-011) and so cheap to probe with.

## Dependencies

- A relational database holding the `firms` and `payments` tables described in
  `docs/challenge.md`, able to decide concurrent requests for one payer without allowing a
  negative balance.
- The seed data in `docs/challenge.md`, for the acceptance scenarios that quote its figures.
- A log destination and a counter mechanism that do not depend on the database, since FR-018a
  requires the indeterminate-outcome marker to be recorded while the database is unreachable,
  and FR-011a puts every denial reason there. Both must be readable by the test suite, because
  the log is now a tested output rather than a convenience.

## Resolved Decisions

`docs/challenge.md` defines only 201 for an accepted request and 422 for one denied on funds.
The three behaviours below were undefined by it, were raised as open questions rather than
guessed, and were decided by the operator on 2026-11-28; D1 and D3 were amended by the operator on
2026-11-29, and each amendment is recorded in place beneath the original decision. They are
recorded here because under the project constitution (Principle VI) an answer that exists only in
conversation has not been resolved.

- **D1 — Two distinct refusal classes.** A request that is not in accordance with the contract is
  400 BAD REQUEST; a request that accords with the contract but is denied by a business rule is
  422 DENIED. Recorded as FR-009 and FR-010. The reason behind a 422 was later withheld from the
  caller entirely — see Clarifications, Session 2026-11-28, and FR-011.

  *Amended 2026-11-29*: the line was originally recorded as readable versus understood-but-refused.
  The operator restated it as conformance to the contract versus a business rule, which is
  decidable by reading the contract rather than by observing a parser. Two rules moved to 400 as a
  result — an unknown field and an empty `payments` list — and the derivation below, which had been
  flagged for correction, is settled by the restated line rather than by analogy.

  *Previously derived, now settled*: the operator's original answer named malformed input for 400
  and funds denial for 422, and placed self-payment and the empty list under 422. An unknown firm
  identifier was neither, so it was classified by analogy and flagged for correction. Under the
  restated line it needs no analogy: a request naming a firm that does not exist accords with the
  contract completely — the identifier is a string of the right type in the right place — and what
  refuses it is a business rule. It is therefore 422, and the empty list, which does *not* accord
  with the contract, is 400.

- **D2 — A firm may not pay itself.** The whole request is denied, including its payments to
  other firms. There is one balance per firm at this point, so a self-payment cannot express
  anything. Recorded as FR-012.

- **D3 — At least one payment is required.** An empty `payments` list is refused rather than
  answered 201 for nothing created. Recorded as FR-013.

  *Amended 2026-11-29*: the refusal is 400 rather than 422. The requirement that at least one
  payment be present is a term of the contract, so an empty list does not accord with it. D3's
  decision — that an empty list is not answered 201 — is unchanged.
