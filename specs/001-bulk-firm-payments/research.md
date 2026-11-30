# Phase 0 Research: Bulk Firm Payments

**Date**: 2026-11-29 | **Plan**: [plan.md](./plan.md) | **Spec**: [spec.md](./spec.md)

## Scope of this document

The operator fixed the stack: latest non-conflicting Ruby, Rails in API-only mode, RSpec,
PostgreSQL, developed and tested inside the devcontainer. **These are settled. No alternatives were
researched and none are offered below.** The only research performed against them was to establish
which concrete versions are current and mutually compatible, which is a fact-finding task, not a
choice.

Three further decisions were handed down with the stack and are likewise not reconsidered here:

- the endpoint does not use Rails parameter parsing — the body is read as raw bytes before any
  middleware parsing or decompression, and validated there;
- ActiveRecord provides migrations, the connection pool and the test harness only — statements
  that move money are handwritten SQL with bind parameters;
- the contract is produced as an OpenAPI document.

What this document records is *how* each of those is realised, and every question the specification
left open that code would otherwise have to guess at. Under Principle VI a guess is prohibited and
an answer that exists only in conversation has not been resolved, so each one below is written as a
decision with its rationale.

Decisions marked **(derived, not stated)** were not given by the operator or the specification. They
are the narrowest reading consistent with the stated requirements, flagged so the operator can
correct them.

Items marked **(must be proven by execution)** are dependency or database semantics that nothing in
this repository may depend on until a test has demonstrated them. They correspond to the four
execution obligations in the Constitution Check of `plan.md`.

---

## 1. Concrete versions

**Decision**: Ruby 4.0.10, Rails 8.1.4.1 (API-only), PostgreSQL 18, RSpec via `rspec-rails`, all
inside the devcontainer.

**Rationale**: Ruby 4.0.10 is the current stable release (2026-11-18); Rails 8.1.4.1 is the current
stable `rails` gem (2026-11-04) and the 8.1 line is the supported one. Rails 8.1 shipped after
Ruby 4.0 and supports it, so the pair does not conflict. PostgreSQL 18 is the current major series.

**Verification**: the devcontainer pins all three, and the first task of implementation asserts the
running versions by execution (`ruby -v`, `Rails.version`, `SELECT version()`) rather than trusting
this paragraph. Recollection is not evidence (Principle VI).

**Alternatives considered**: none — the stack is settled by the operator.

---

## 2. Reading the body as raw bytes

**Decision**: a two-middleware gate above the Rails application, and Rails parameter parsing
removed entirely.

1. `CorrelationId` is inserted at the very top of the stack. It settles the correlation id
   (section 7) and writes the `X-Request-ID` response header on the way out, so *every* response
   carries it — including responses the gate below it generates and any the framework generates
   (FR-019).
2. `RawBodyGate` sits immediately beneath it. For the endpoint's path and method it:
   - rejects a missing or non-JSON `Content-Type` with 415 before touching the body;
   - reads `rack.input` in bounded chunks, stopping as soon as more than 4 MiB has arrived, and
     answers 413 without draining the rest (FR-009d, FR-009e);
   - stores the bytes, unmodified and still binary-encoded, under an env key, and never parses
     them.
   For any other path it passes the request through untouched.
3. `ActionDispatch::Request.parameter_parsers` is set to an empty hash. Parameter parsing in Rails
   is lazy — it happens when `params` is first touched — so deleting the parsers removes the
   possibility rather than merely the habit. The controller never calls `params`.

**Rationale**: FR-009b forbids any caller input from producing a 500. A framework parser that
raises where the application does not rescue is exactly how that guarantee is lost, so the parser
is removed rather than wrapped. Reading the bytes before any decompression also means a
`Content-Encoding: gzip` body is never expanded: it reaches validation as bytes that are not valid
UTF-8 and is answered 400, which is the correct answer for a document the contract does not define.

**(must be proven by execution)** The assembled middleware stack contains no body parser and no
decompressor above the application. This is asserted against the real stack
(`Rails.application.middleware`), not against the configuration that was intended to produce it,
and a gzip-encoded body is driven through the endpoint to confirm it is not expanded.

**(derived, not stated)** 404 and 405 are left to Rails routing rather than moved into the gate:
`POST /bulk_payments` routes to the controller, a route matching the same path on other verbs
answers 405 with an `Allow: POST` header, and a catch-all answers 404. Putting path knowledge in
the gate would duplicate the routing table in two places that could disagree.

**Alternatives considered**: reading the body inside the controller via `request.raw_post`. Rejected
because the size gate must refuse an oversized body *without reading it to the end* (FR-009d), and
by the time a controller action runs the body has already been read into the request object.

---

## 3. Parsing the document strictly

**Decision**: a single `JSON.parse` call with explicit options, preceded by an explicit UTF-8
validity check on the raw bytes.

```
bytes.force_encoding(Encoding::UTF_8).valid_encoding?   # false → 400
JSON.parse(text, allow_duplicate_key: false, max_nesting: 4, create_additions: false)
```

Every `JSON::ParserError` from this call is a 400. One call therefore disposes of all five hazards
of FR-009f: a repeated key raises, a root that is not an object is caught by the type check that
follows, nesting past the contract's shape exceeds `max_nesting`, trailing data raises, and invalid
UTF-8 is caught by the pre-check.

**Rationale for `allow_duplicate_key: false` being passed explicitly**: the json gem's default has
changed across versions — json 2.13+ warns and takes the last value, json 3.0+ raises. Passing the
option explicitly makes the behaviour a property of this repository rather than of whichever json
version resolves, which is what FR-009f requires: the platform must not silently pick one of two
values. The `json` gem is pinned in the `Gemfile` for the same reason.

**Rationale for `max_nesting: 4`**: the contract's own shape is object → array → object → scalar,
which is depth 3. Four admits every valid document with one level of slack and rejects anything
deeper. The gem's default of 100 would admit documents the contract cannot describe.

**(must be proven by execution — all of it)** FR-009g makes the whole of the platform's JSON
behaviour a mandatory, enumerated test corpus, executed against the running endpoint. That
requirement exists because of what this section found: the json gem's `allow_duplicate_key` default
changed at 2.13 and changes again at 3.0, `max_nesting`'s default is a gem decision, and the gem's
changelog does not state its behaviour on trailing data or on invalid UTF-8 at all. Documentation
is therefore not a basis for any claim here. The corpus FR-009g enumerates covers, at minimum:

- the five FR-009f hazards — duplicate key (at both levels, with differing and identical values),
  non-object root, over-nesting, trailing data (`{} garbage` and `{}{}`), invalid UTF-8 (lone
  continuation byte, truncated sequence, overlong encoding, encoded surrogate);
- an empty body, a whitespace-only body, a truncated document, an unterminated string;
- a UTF-8 BOM, and a body encoded as UTF-16 or UTF-32;
- an unpaired surrogate escape, a raw control byte in a string literal, a raw unescaped newline in
  a string literal;
- non-JSON that looks like JSON: `//` comments, single quotes, unquoted keys, trailing comma,
  `NaN`, `Infinity`;
- a number too large to represent, an amount sent as a number, `payments` sent as an object;
- `\u0000` and U+FFFD inside a description (FR-002b);
- and the cases that must be **accepted**: escaped newlines and tabs stored intact, 500 surrogate
  escape pairs accepted as 500 code points, `\u` escapes of ASCII stored as the characters they
  denote.

Two of these deserve naming as the ones most likely to be got wrong. **A raw newline inside a JSON
string is invalid JSON**, even though FR-002b now permits a newline as description *content* — a
multi-line description arrives as `\n`, and the raw form is a 400 from the parser, not from the
description rule. And **a surrogate escape pair is one code point**, so a 500-pair description is
2,000 bytes and must be accepted; counting UTF-16 units would reject it and counting bytes would
reject it four times over.

**Alternatives considered**: a hand-written parser (rejected — far more code than the requirement
justifies, and a new source of the unhandled errors FR-009b forbids); `Oj` in strict mode (rejected
under Principle II — the stdlib gem, configured explicitly, already satisfies every stated rule, so
a dependency cannot be justified against a requirement).

### What execution found (T027, json 3.2.0)

The obligation above was discharged by `spec/unit/json_parse_behaviour_spec.rb`, driving the
installed gem. It corrected **two factual errors in this section**. Neither changes a decision; both
change a mechanism this section asserted, and they are recorded here rather than worked around.

1. **`create_additions: false` does not exist on `JSON.parse` in json 3.x.** Passing it raises
   `ArgumentError: unknown keyword: create_additions`. The call is therefore
   `JSON.parse(text, allow_duplicate_key: false, max_nesting: 4)` — two options, not three. The
   intent is unaffected and is now *stronger* than the option would have made it: `parse` never
   creates additions and cannot be asked to, so a document carrying `json_class` is data rather
   than a deserialisation gadget. Asserted by execution, including that the option is rejected.

2. **The UTF-8 pre-check does not catch a UTF-16 or UTF-32 body.** This section lists both among
   the cases it catches. It does not, for an arithmetic reason: UTF-16BE `{}` is the four bytes
   `00 7B 00 7D`, and NUL, `{`, NUL, `}` is *valid* UTF-8. The pre-check passes such a body
   through and the parser refuses it instead. The caller-visible outcome is unchanged — both are
   400, which is all the contract promises — so this is a correction to the stated sequence, not
   to the answer. The remaining pre-check cases (lone continuation byte, truncated sequence,
   overlong encoding, encoded surrogate) do behave as this section states.

Everything else in the enumerated corpus behaved as this section claims, including the two cases
named as most likely to be got wrong: a raw newline inside a string literal raises, and 500
surrogate escape pairs are read as 500 code points in 2,000 bytes.

**Both corrections are the operator's to confirm.** They were applied because the alternative was
either a call that cannot execute or a test asserting a mechanism that does not hold.

---

## 4. Ordering the refusal rules

**The dividing line, set by the operator on 2026-11-29** (amending the spec — see §4a):

- **400** — the request is not in accordance with the contract.
- **422** — the request is in accordance with the contract, but a business rule denies it.

That is the whole rule, and it is a sharper line than "readable" versus "understood but refused":
conformance is a property of the document against the published contract, decidable by reading
`contracts/openapi.yaml`, whereas readability is a property of a parser. Two consequences follow,
each moving a rule the specification had placed at 422 (since amended — see §4a):

- **An unknown field is 400.** `additionalProperties: false` is a contract term. A document
  carrying `"currency": "EUR"` does not conform, so it is not in accordance with the contract and
  never reaches a business rule.
- **An empty `payments` list is 400.** `minItems: 1` is a contract term by the same reasoning.

**Decision**: the document is checked in five ordered stages, and the first stage that produces a
fault decides the response.

| Stage | Needs | Produces |
|---|---|---|
| 1. Transport | nothing | 404, 405, 415, 413 |
| 2. Readability | the bytes | 400 — encoding, parse, duplicate key, depth, trailing data, root type |
| 3. Contract conformance | the parsed document | 400 — missing field, wrong type, **unknown field**, amount shape, description rules, **empty list**, >1,000 payments, >per-payment limit |
| 4. Business rules, request-only | the parsed document | 422 — payer is also a payee |
| 5. Business rules, stored-data | the transaction | 422 — unknown firm, insufficient funds, payee ceiling |

Stages 2 and 3 are both "not in accordance with the contract" and are separate only because stage 2
works on bytes and stage 3 on a parsed document. Stages 4 and 5 are both business rules and are
separate only because stage 4 needs no stored data.

**The precedence question dissolves.** The earlier draft had to decide what happens when a document
violates both an unknown-field rule and an amount rule, and derived that 400 wins. Under the
operator's line there is no conflict to settle: both are stage-3 contract faults, both are 400, and
the only remaining question is *which* 400 is reported — answered below.

**Why self-payment stays at 422.** It is the one business rule that needs no stored data. A document
whose `payee_firm_uuid` equals its `payer_firm_uuid` conforms to the contract completely — every
field is present, every type and pattern correct. What refuses it is the platform's rule that a firm
has one balance, so paying itself cannot express anything. By the operator's line that is a business
rule, so 422, and the whole request is denied including its payments to other firms (FR-012). The
contract document therefore states this as a business rule answered 422 rather than as a schema
constraint, because a schema constraint would imply 400.

**Rationale for stages 1–4 preceding the transaction**: no stage before 5 needs stored data, so no
connection is checked out and no row is locked for any request refused by one. That satisfies
FR-013c's requirement that the unknown-field check be decided before the transaction opens, and US4
scenario 28's assertion that no row was locked — both now hold *more* strongly, since an unknown
field is refused one stage earlier than before. It also means the hostile-input corpus of FR-009c
never reaches the database.

**(derived, not stated)** Within a stage, the *first* fault in document order is reported, and only
one. FR-009a requires "the path of the field that failed" in the singular, so a single fault is
reported rather than a collection.

---

## 4a. What this correction changes in the specification

The operator's line in §4 contradicted decisions recorded in `spec.md`, which placed unknown fields
and the empty list at 422. **`spec.md` was amended on the operator's instruction on 2026-11-29** and
now states the conformance line throughout; the superseded answers are left in place and marked, so
the reasoning that produced them is not lost. The table records what moved.

| Rule | spec.md said | Now | Amended in |
|---|---|---|---|
| Unknown field, either level | 422, empty body, reason in the log only | **400** with error code, field path and rule | Clarifications (new session, old entry marked superseded); FR-009; FR-010; FR-013c; US4 narrative and scenarios 27, 28; Edge Cases; SC-011; D1 |
| Empty `payments` list | 422 | **400** | FR-009; FR-010; FR-013; US4 narrative and scenario 7; Edge Cases; D1; D3 |

Also amended: FR-009a's rationale (a 400 names a mismatch against a public contract rather than
"a property of the caller's own request"), and D1's flagged-for-correction derivation about an
unknown firm identifier, which the restated line settles without analogy — such a request accords
with the contract, so a business rule refuses it and it is 422.

Two things improve as a result, and both are worth stating because they were costs the spec
accepted deliberately:

1. **An unknown field becomes diagnosable by the caller.** SC-011 currently concedes that the
   unknown-field denial is "diagnosable only from the log" — a caller sending `"currency": "EUR"`
   got a bare 422 and no way to learn why. It now receives a 400 naming the field. No disclosure
   rule is weakened: which fields the contract defines is public, so naming an undefined one reveals
   nothing about stored data, which is exactly the test FR-009a sets for a 400.
2. **Every remaining 422 reason is a business rule**, and all but self-payment depend on stored
   data. FR-011's indistinguishability requirement gets easier to hold and easier to test, because
   the 422 set is now smaller and more homogeneous.

D3's intent survives: an empty `payments` list must not be answered 201 for nothing created. It is
still refused — as 400 rather than 422.

---

## 5. Amounts: string to integer cents

**Decision**: a strict regex admits the value, then string decomposition converts it. No float, no
`BigDecimal`, no rounding of any kind.

```
/\A(0|[1-9][0-9]*)(\.[0-9]{1,2})?\z/
```

The match's integer part and fractional part are each converted with `String#to_i`, the fraction is
padded to two digits, and the result is `dollars * 100 + cents`. `"6250"` → 625,000. `"5800.5"` →
580,050. `"1200.75"` → 120,075. The value must then be strictly greater than zero and at most
2,147,483,647 (FR-004b).

**Rationale**: the regex rejects, before any arithmetic, exactly the shapes US4 scenario 2 names —
`"0"` (fails the positivity check), `"-5.00"`, `"1.005"`, `"1,200.75"`, `""` — and a leading-zero
form such as `"01.00"`, which the contract does not define. A JSON number rather than a string
fails the type check in stage 3 before reaching here. `BigDecimal` is permitted by Principle IV but
is not used: string decomposition on an already-validated shape is exact by construction and
introduces no library whose rounding modes could ever be reached. No code path converts an amount
to `Float`, and the suite proves it with `"1200.75"` and `"0.10"` — values with no exact binary
representation — asserting 120,075 and 10.

**Alternatives considered**: `BigDecimal(amount) * 100` (rejected — correct, but it puts a decimal
library on the money path for no gain over decomposing a string already proven to be two integers);
`to_f` (prohibited outright by Principle IV).

---

## 6. Firm identifiers stay TEXT, and are compared case-insensitively

**Decision**: `firms.uuid` is `TEXT`, exactly as `docs/challenge.md` writes it, and a caller's
`payer_firm_uuid` / `payee_firm_uuid` is validated only as "is a JSON string". Because the column is
text rather than a native `uuid`, **every comparison of an identifier folds case** (FR-001a):

- `CREATE UNIQUE INDEX … ON firms (lower(uuid))` rather than `UNIQUE (uuid)`. A plain unique index
  would admit `3F1C9A2E-…` beside `3f1c9a2e-…` as two firms sharing one public identity — the
  destination of a payment would be ambiguous, which is unacceptable on a money path.
- The locking statement reads `WHERE lower(uuid) = ANY($1)` with the identifiers lower-cased before
  binding, so it uses that index instead of falling back to a scan.
- The self-payment check, the distinct lock set and the credit map all key on the folded identifier.
  This is the part that is easy to miss: a payer `ABC…` paying a payee `abc…` is a self-payment and
  must be denied, and a payee named twice in different cases must be one locked row and one summed
  credit.

**Rationale**: a UUID's canonical textual form permits either hexadecimal case, so two spellings of
one UUID denote one identity. Storing them as text does not change that; it only moves the
responsibility for honouring it from the column type to us. Without the folding, a firm that exists
is reported unknown when a caller happens to send upper case — and because FR-011 makes every denial
silent, the caller could never find out why.

**(derived, not stated)** The stored text is not normalized. The folding governs comparison only,
so the seed data's spelling survives verbatim, consistent with FR-002b's treatment of descriptions.

**(derived, not stated)** `lower()` in PostgreSQL and `String#downcase` in Ruby are both applied,
on either side of the boundary, and they agree for ASCII hex — which is what a UUID is. For a
non-UUID string carrying exotic characters the two could disagree; the consequence is only a
lookup miss, i.e. a correct "no such firm", never a false match onto the wrong firm.

**Rationale**: this is the one place where matching the challenge's schema is also the safer
engineering choice. A PostgreSQL `uuid` column would reject a non-UUID string at the bind
parameter with `PG::InvalidTextRepresentation` — a database error on the request path, raised by
caller input, which is precisely the route to a 500 that FR-009b forbids. With `TEXT`, an
unparseable identifier is simply a value that matches no row, and the request is denied 422 like
any other unknown firm. No UUID format rule is invented, because the specification states none
(Principle VI).

**Alternatives considered**: a `uuid` column with a format pre-check in Ruby. Rejected: it adds a
validation rule the specification never states, and it would have to answer 400 or 422 for a
malformed identifier — a classification nobody asked for and a new probe channel.

---

## 7. Correlation id

**Decision**: the caller's `X-Request-ID` is adopted when it matches `/\A[\x20-\x7E]{1,128}\z/`,
and a `SecureRandom.uuid` is generated otherwise — whether the header is absent, too long, or
carries any character outside printable ASCII. The id is echoed on every response and appears on
every log line.

**Rationale**: FR-019a states both the bound and the character set and states why — the value is
written into log lines, where a newline would let a caller forge entries. Rejecting the header with
an error would be worse than replacing it: a correlation id is a diagnostic, and a request should
not fail for carrying a bad one. Replacement is also what the spec's US4 scenario 14 asserts.

**(derived, not stated)** The replacement is silent to the caller — the response simply carries the
generated id — but the substitution is logged, so an operator chasing a caller's reported id can see
that it was replaced and why.

---

## 8. The money path: handwritten SQL

**Decision**: every statement touching `firms.balance_cents` or `payments` is written by hand and
executed through the ActiveRecord connection with bind parameters, inside one transaction opened in
`BulkPaymentService#call`. No model class, no `update!`, no `insert_all`, no Arel.

The transaction's statements, in order:

1. **The lock, first and single**:
   `SELECT id, uuid, balance_cents FROM firms WHERE uuid = ANY($1) ORDER BY id FOR UPDATE`
   where `$1` is the distinct set of identifiers named by the request — the payer and every payee
   together (FR-016a, FR-016b).
2. The returned set is checked: fewer rows than distinct identifiers means a firm does not exist →
   422. The payer's balance is read *from this locked set*, never by an earlier unlocked read.
3. Funds check, payee-ceiling check — integer comparisons in Ruby on values read under the lock.
4. `UPDATE firms SET balance_cents = balance_cents - $1 WHERE id = $2` for the payer.
5. One `UPDATE … + $1 …` per distinct payee, with the summed credit for that payee.
6. One multi-row `INSERT INTO payments (payer_firm_id, payee_firm_id, amount_cents, description,
   batch_id) VALUES …` carrying every payment of the request, all sharing one `batch_id`.

**Rationale**: the constitution requires the locking statement to be the transaction's first and to
acquire every row in one global order. That is a property of a specific statement, so the statement
belongs in the repository verbatim rather than being emitted by a query builder whose output could
change with a gem upgrade. Bind parameters are non-negotiable: the description is caller-controlled
free text, including quotes.

**Mechanism**: `ActiveRecord::Base.connection.exec_query(sql, name, binds)` with
`ActiveRecord::Relation::QueryAttribute` binds. This keeps the statement inside ActiveRecord's pool
and transaction — which is what the operator's decision reserves ActiveRecord for — while the SQL
itself is handwritten. Checking out `raw_connection` directly is not used, because it would place
the statement outside the transaction ActiveRecord is managing.

**(must be proven by execution)** That PostgreSQL acquires the row locks in `ORDER BY` order for
this statement, under the plan the optimiser actually chooses. The entire deadlock-freedom argument
of FR-016a rests on it, and FR-016c forbids arguing it from the design. The evidence is the
concurrency suite: two firms paying each other, and overlapping payee sets named in opposite
orders, driven repeatedly against real PostgreSQL with the assertion that no deadlock error reaches
any caller.

**Defence in depth**: a `CHECK (balance_cents >= 0)` constraint on `firms`. It encodes FR-016
directly in the only place that is true for every instance at once, and it is not a substitute for
the lock — if it ever fires, a bug exists and the request becomes an error rather than a silent
overdraft.

---

## 9. Classifying the outcome: 422, 500 or 503

**Decision**: the service records whether the commit has been *issued*, and classifies any raised
error against that flag.

| Condition | Answer | Why |
|---|---|---|
| No connection could be obtained (`ActiveRecord::ConnectionNotEstablished`, `ConnectionTimeoutError`) | **503** | Nothing can have been written; a retry is safe (FR-018b) |
| A definite rollback reported by the driver — serialization failure (SQLSTATE 40001), deadlock detected (40P01), or any error raised before the commit was issued | **503** | The database states the transaction did not commit |
| Any error raised once the commit has been issued and not definitively rolled back — `PG::UnableToSend`, `PG::ConnectionBad`, a commit-time timeout, an ambiguous driver error | **500** | Genuinely indeterminate (FR-018) |
| A business rule refused the request | **422** | A decided outcome, not a failure |

**Rationale**: FR-018b allows 503 only where the platform *establishes* that nothing was written;
everything else that is not a decided outcome is 500. The flag makes that distinction explicit in
one place rather than leaving it to the shape of an exception message. 40P01 appearing here is not
a contradiction of FR-016a — FR-016a makes a cycle impossible to form, and this row exists so that
if the lock ordering were ever wrong the caller would be told a retry is safe rather than told the
money is in doubt.

**(derived, not stated)** `PG::QueryCanceled` (statement timeout) is classified by the same flag:
before the commit is issued it is 503, during the commit it is 500. The specification names
"the commit times out" as a 500 case but does not name a statement timeout earlier in the
transaction; the flag answers both by the same rule.

**The values, set in `config/database.yml` on every connection the application checks out**
(T008): `lock_timeout = 2s`, `statement_timeout = 5s`. These are what make the
`PG::QueryCanceled` row above reachable at all — with both at PostgreSQL's default of `0` a
thread waiting on the payer's row lock waits forever, and the 503 branch is dead code. A bounded
wait is therefore not a tuning choice but the precondition for FR-018b being answerable. What the
two values buy is asserted by T086, where the endpoint and the classifier exist; T007 asserts only
that they are in force on the application's own connection.

**What execution found (T086): the row names the wrong class for a lock wait.**
`PG::QueryCanceled` is what `statement_timeout` raises. A `lock_timeout` expiry raises
`PG::LockNotAvailable`, wrapped by ActiveRecord as `LockWaitTimeout`, with the message
"canceling statement due to lock timeout". Both were observed by execution: a row held under
`FOR UPDATE` by another transaction produced `ActiveRecord::LockWaitTimeout` after 2.01 s, and a
statement outliving `statement_timeout` produced `ActiveRecord::QueryCanceled`.

The decision in this section is unaffected: neither class is matched by name anywhere, both fall to
the commit-issued rule, and both are answered 503 before the commit and 500 during it. Only the
class named in the table above is wrong, and it is the operator's to correct. The point the row was
making — that a bounded wait is what makes the 503 branch reachable at all — is now demonstrated:
the request was answered 503 after 2.01 s instead of parking forever.

---

## 10. The indeterminate-outcome marker, logging and counters

**Decision**: structured JSON lines to the Rails logger (stdout in the container), plus an
in-process counter registry. Neither touches the database.

- Every request produces one log line carrying the correlation id, the outcome, and — for an
  accepted request — the `batch_id` (FR-018d requires both ids on the line, so one lookup leads
  from the caller's id to the rows).
- Every denial logs its reason and increments that reason's counter (FR-011a). The reason appears
  nowhere else, and never in a response.
- An indeterminate outcome logs its own entry and increments a dedicated counter (FR-018a).

**Rationale**: FR-018a forbids a database write as the means of recording an unknown outcome,
because the database being unreachable is the expected cause. Stdout satisfies that, and US5
scenario 3 tests it with the database entirely unreachable.

**On Principle V**: counters are in-process and therefore per-instance. This is not shared state in
the prohibited sense — no counter is read while deciding any request, and no request's outcome
depends on one. They are write-only observability, and the suite reads them to prove a reason was
recorded. Aggregating counters across instances is not in scope.

**(derived, not stated)** The log is JSON lines rather than prose, so the suite can assert on a
parsed field rather than on a message substring. The spec requires the log to be readable by the
test suite and does not prescribe a format.

---

## 11. The devcontainer and the test database policy

**Decision**: `.devcontainer/devcontainer.json` with a Compose file defining two services — the
Ruby application container and a PostgreSQL 18 container. Everything, including the whole test
suite, runs inside it. SQLite is not in the `Gemfile` at all.

**Rationale**: the constitution forbids SQLite from standing in for PostgreSQL in any test asserting
atomicity, locking or constraints, and the concurrency suite is the heart of this feature's
evidence. Having only PostgreSQL present makes the substitution impossible rather than merely
discouraged.

**(derived, not stated)** The concurrency suite runs with transactional fixtures **off** and cleans
by truncation. Threads driving overlapping requests need independent connections, which a shared
wrapping transaction would defeat — the test would prove nothing, which is worse than no test.
Unit and request specs keep transactional fixtures on.

---

## Consolidated decision list

| # | Decision | Rationale | Alternatives considered |
|---|---|---|---|
| 1 | Ruby 4.0.10, Rails 8.1.4.1 API-only, PostgreSQL 18, RSpec, devcontainer | Current, mutually compatible; stack settled by operator | None — not open |
| 2 | `CorrelationId` + `RawBodyGate` above the stack; `parameter_parsers` emptied | No framework parser may see caller input (FR-009b) | `request.raw_post` in the controller — too late for the 413 gate |
| 3 | One `JSON.parse` with `allow_duplicate_key: false`, `max_nesting: 4`; UTF-8 pre-check | Disposes of all of FR-009f in one call; behaviour pinned to this repo, not to a gem default | Hand-written parser; `Oj` — neither justifiable under Principle II |
| 4 | 400 = not in accordance with the contract; 422 = conforms but a business rule denies it. Five ordered stages; stages 1–4 need no stored data | The operator's line (2026-11-29). Moves unknown field and empty list to 400; no row is locked for any refused request | Readability vs. understood-but-refused — the line the spec drew, superseded |
| 5 | Regex + string decomposition to integer cents | Exact by construction; no decimal library on the money path | `BigDecimal`; `to_f` (prohibited) |
| 6 | `firms.uuid` stays `TEXT` | A `uuid` column turns a malformed identifier into a database error — a caller-triggered 500 | `uuid` column plus a format pre-check |
| 7 | Adopt `X-Request-ID` only if ≤128 printable-ASCII chars, else generate | FR-019a; a bad diagnostic header must not fail a request | Rejecting the request |
| 8 | Handwritten SQL with binds via `exec_query`; ordered `SELECT … FOR UPDATE` first | The locking statement is the correctness argument, so it lives in the repo verbatim | Arel / model methods; `raw_connection` outside the transaction |
| 9 | Commit-issued flag classifies 500 vs 503 | FR-018b permits 503 only where nothing can have been written | Classifying by exception class alone |
| 10 | JSON-line logs + in-process counters, no database | FR-018a — the database is the expected casualty | A database-backed marker (prohibited) |
| 11 | Devcontainer with PostgreSQL; no SQLite in the `Gemfile` | Makes the prohibited substitution impossible | SQLite for unit speed |

## Open questions

None. `spec.md`, this plan and `contracts/openapi.yaml` now agree on the 400/422 line of §4; the
spec amendments are enumerated in §4a and were applied on the operator's instruction.

Every NEEDS CLARIFICATION raised while filling the Technical Context was resolved,
either as a decision or as an execution obligation. Nothing in this plan rests on an unverified
assumption, and the four items marked **(must be proven by execution)** are carried into
`tasks.md` as tests that run before the code depending on them is written.
