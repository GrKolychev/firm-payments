# Bulk Firm Payments

A web service that receives bulk payment requests from a single firm: one firm pays many firms in
one request, and the request is applied in full or not at all.

`POST /bulk_payments` is the only endpoint. A request is accepted with `201` and an empty body, or
refused. Nothing partial is ever applied.

The feature's specification, plan, research notes, data model and contract live under
[`specs/001-bulk-firm-payments/`](specs/001-bulk-firm-payments/); the original brief is
[`docs/challenge.md`](docs/challenge.md).

---

## Running it

### Prerequisites

Docker, and nothing else. Ruby, Rails, the test suite and PostgreSQL all run inside the container.
Nothing is ever installed on, or run against, the host.

### Option A — open the devcontainer

`.devcontainer/devcontainer.json` is a Compose-based devcontainer pinning Ruby 4.0.10 and
PostgreSQL 18, forwarding port 3000, and running `bin/setup` on create. Open the repository in it,
then from the application container:

```bash
bin/rails db:seed              # the three firms of docs/challenge.md
bin/rails server -b 0.0.0.0    # http://localhost:3000, forwarded to the host
```

### Option B — plain Docker Compose

```bash
docker compose -f .devcontainer/compose.yaml up -d
docker compose -f .devcontainer/compose.yaml exec app bash
```

Then, inside the container:

```bash
bin/setup                      # bundle install, create and migrate development and test
bin/rails db:seed              # the three firms of docs/challenge.md
bin/rails server -b 0.0.0.0
```

> **Note on reaching the service from the host.** `compose.yaml` publishes no port — the
> devcontainer forwards 3000 itself, and the database is deliberately reachable only from the app
> service. Under Option B, `curl` from a second shell inside the container
> (`docker compose -f .devcontainer/compose.yaml exec app bash`). To reach it from the host
> instead, add a published port to the `app` service in `.devcontainer/compose.yaml`:
>
> ```yaml
>     ports:
>       - "3000:3000"
> ```

### Confirm the environment is the one the plan names

Worth doing before anything else, and worth reading the output rather than assuming it:

```bash
ruby -v                                                                     # 4.0.10
bin/rails runner 'puts Rails.version'                                       # 8.1.4.1
bin/rails runner 'puts ActiveRecord::Base.connection.select_value("SELECT version()")'
bin/rails runner 'p ActionDispatch::Request.parameter_parsers'              # expect {}
bin/rails middleware                                                        # no parser, no decompressor
```

### Look at the balances

There is no read endpoint — see [Declared gaps](#declared-gaps--what-this-service-does-not-do) —
so inspect state directly:

```bash
bin/rails runner 'ActiveRecord::Base.connection.exec_query("SELECT name, balance_cents FROM firms ORDER BY id").each { |r| puts format("%-22s %12d", r["name"], r["balance_cents"]) }'
```

```
Pinecrest CPA Group         5000000
Lopez Bookkeeping             50000
Nair Tax Services            200000
```

---

## Trying it: request and response

Every exchange below was captured from a running server against the seeded database. Noise headers
are stripped; nothing else is edited.

### The challenge's sample request

```bash
curl -i -X POST http://127.0.0.1:3000/bulk_payments \
  -H 'Content-Type: application/json' \
  -H 'X-Request-ID: sample-001' \
  --data-binary '{
    "payer_firm_uuid": "3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41",
    "payments": [
      { "amount": "6250",    "payee_firm_uuid": "e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25", "description": "Overflow returns, August 2026" },
      { "amount": "5800.5",  "payee_firm_uuid": "e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25", "description": "Amended returns, August 2026" },
      { "amount": "1200.75", "payee_firm_uuid": "8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10", "description": "Bookkeeping cleanup, 3 clients" }
    ]
  }'
```

```http
HTTP/1.1 201 Created
x-request-id: sample-001
```

The body is empty. A `201` carries no `batch_id`, no row ids and no count of rows written — see
[What never leaves the service](#what-a-refusal-tells-you).

Balances afterwards, matching the challenge's table exactly — note that Nair, named twice, received
one credit of both payments summed while two payment rows were written:

```
Pinecrest CPA Group         3674875     $36,748.75
Lopez Bookkeeping            170075      $1,700.75
Nair Tax Services           1405050     $14,050.50
```

### A denial: `422`, and always bare

These three requests are refused for three different reasons. **The responses are identical**, by
design — a distinguishable denial is a probe into another firm's balance.

```bash
# the payer holds $36,748.75 and is asked for $40,000
--data-binary '{"payer_firm_uuid":"3f1c9a2e-...","payments":[{"amount":"40000","payee_firm_uuid":"8b2e4c71-...","description":"Too much"}]}'
```

```http
HTTP/1.1 422 Unprocessable Content
x-request-id: denied-002
```

```bash
# a payee that is not on the platform
--data-binary '{"payer_firm_uuid":"3f1c9a2e-...","payments":[{"amount":"1.00","payee_firm_uuid":"00000000-0000-4000-8000-000000000000","description":"Nobody"}]}'
```

```http
HTTP/1.1 422 Unprocessable Content
x-request-id: denied-003
```

```bash
# the payer pays itself, its own identifier upper-cased
--data-binary '{"payer_firm_uuid":"3f1c9a2e-...","payments":[{"amount":"1.00","payee_firm_uuid":"3F1C9A2E-...","description":"Itself, upper-cased"}]}'
```

```http
HTTP/1.1 422 Unprocessable Content
x-request-id: denied-004
```

No body, no reason, no header difference. The only way to tell them apart is the log — see
[Telling the three denials apart](#telling-the-three-denials-apart).

### A rejection: `400`, naming what to fix

Unlike a denial, a `400` tells the caller what is wrong, because the fault is a property of the
document rather than of anyone's balance. The submitted value is never echoed back.

| Request | Response |
|---|---|
| `"amount": "10.001"` | `{"error":"invalid_amount","field":"payments[0].amount","rule":"must be a string holding a positive US dollar value with at most two decimal places"}` |
| `"amount": 1200.75` (a JSON number, not a string) | `{"error":"invalid_amount","field":"payments[0].amount","rule":"must be a string holding a positive US dollar value with at most two decimal places"}` |
| `"currency": "EUR"` added at the root | `{"error":"unknown_field","field":"currency","rule":"is not a field defined by this contract"}` |
| `"payments": []` | `{"error":"empty_payments","field":"payments","rule":"must contain at least one payment"}` |
| `{"payer_firm_uuid":` — truncated JSON | `{"error":"malformed_body","field":"","rule":"must be a single valid UTF-8 JSON object"}` |

All five answered `HTTP/1.1 400 Bad Request` with
`content-type: application/json; charset=utf-8`. `field` is empty when the fault belongs to the
whole body rather than to one field, as with malformed JSON.

### Transport refusals

```bash
curl -i -X POST http://127.0.0.1:3000/bulk_payments --data-binary @sample.json   # no Content-Type
```

```http
HTTP/1.1 415 Unsupported Media Type
x-request-id: rejected-010
```

The body is never read. Content type and the 4 MiB ceiling are both settled above the application,
before any field is examined.

```bash
curl -i -X GET http://127.0.0.1:3000/bulk_payments
```

```http
HTTP/1.1 405 Method Not Allowed
allow: POST
x-request-id: rejected-011
```

```bash
curl -i http://127.0.0.1:3000/firms
```

```http
HTTP/1.1 404 Not Found
x-request-id: rejected-012
```

### A correlation id the platform will not adopt

Sent with a 129-character `X-Request-ID`, one over the limit. The id is **replaced**, silently, and
the request proceeds on its merits — a bad diagnostic header never fails a request:

```http
HTTP/1.1 201 Created
x-request-id: af09abd5-dd97-4352-8877-1c1f54b27af2
```

### Telling the three denials apart

The reason for every refusal exists in exactly one place: the log. These are the lines the exchanges
above actually emitted, in order, one per request:

```json
{"correlation_id":"sample-001",   "outcome":"applied",  "batch_id":"4cb1dbb7-edf7-4282-b62b-d7d8a8d4db42"}
{"correlation_id":"denied-002",   "outcome":"denied",   "reason":"insufficient_funds"}
{"correlation_id":"denied-003",   "outcome":"denied",   "reason":"unknown_firm"}
{"correlation_id":"denied-004",   "outcome":"denied",   "reason":"self_payment"}
{"correlation_id":"rejected-005", "outcome":"rejected", "reason":"invalid_amount"}
{"correlation_id":"rejected-007", "outcome":"rejected", "reason":"unknown_field"}
{"correlation_id":"rejected-008", "outcome":"rejected", "reason":"empty_payments"}
{"correlation_id":"rejected-009", "outcome":"rejected", "reason":"malformed_body"}
{"correlation_id":"af09abd5-dd97-4352-8877-1c1f54b27af2", "outcome":"applied", "batch_id":"4b36051e-d984-4714-8701-eff511555a9c"}
```

Three things to notice. The correlation id on every line is the one the caller was given, so a
caller's report leads straight to its line. An accepted request's line carries the `batch_id`, so
that line leads on to its rows. And the replaced correlation id appears as the generated value, not
the caller's rejected one — the id is never written to a log as the caller sent it.

**A description never appears on any log line**, at any status. A description may legitimately
contain a newline, so logging one would let a caller forge log entries.

---

## How a request travels

### The shape of it

```
          POST /bulk_payments
                  |
   [0] CorrelationId .................. adopt or generate the id; write it on the way out
                  |
   [1] RawBodyGate ................... 415 wrong/absent content type
                  |                     413 body over 4 MiB, refused without reading to the end
                  |                     captures the raw bytes, unparsed, under an env key
                  |
   ... the rest of the Rails stack, with no body parser and no decompressor ...
                  |
       routes.rb ..................... POST -> controller; any other method -> 405; else 404
                  |
   BulkPaymentsController#create ..... stages 2, 3 and 4, in order; never calls `params`
                  |
   BulkPaymentService#call ........... THE transaction boundary; stage 5 and the writes
                  |
        +---------+----------+-----------------+
        |         |          |                 |
   FirmLocker  BalanceWriter  PaymentWriter  OutcomeClassifier
   one ordered  debit and      multi-row      driver error -> 422 / 500 / 503
   SELECT ...   credit         INSERT
   FOR UPDATE
```

### The five ordered stages

The first stage that produces a fault decides the response. The dividing line is one question:
**does the request conform to the contract?** If not, `400`. If it does and a business rule denies
it anyway, `422`.

| Stage | Needs | Produces |
|---|---|---|
| 1. Transport | nothing | `404`, `405`, `415`, `413` |
| 2. Readability | the bytes | `400` — encoding, parse, duplicate key, depth, trailing data, root type |
| 3. Contract conformance | the parsed document | `400` — missing field, wrong type, unknown field, amount shape, description rules, empty list, >1,000 payments, >per-payment limit |
| 4. Business rules, request-only | the parsed document | `422` — the payer is also a payee |
| 5. Business rules, stored-data | the transaction | `422` — unknown firm, insufficient funds, payee ceiling |

**No stage before 5 needs stored data.** No connection is checked out and no row is locked for any
request refused by stages 1 to 4 — so the entire hostile-input corpus never reaches the database,
and a misspelled field is refused before a lock is taken.

### The request body is never parsed by the framework

`ActionDispatch::Request.parameter_parsers` is set to `{}` and the controller never calls `params`.
Parameter parsing in Rails is lazy, so an empty registry removes the possibility rather than the
habit. `RawBodyGate` reads `rack.input` in bounded chunks and stores the bytes unmodified, still
binary-encoded, under an env key.

This is not fastidiousness. No caller input may produce a `500`, and a framework parser that raises
where the application does not rescue is exactly how that guarantee is lost. Reading the bytes
before any decompression also means a `Content-Encoding: gzip` body is never expanded: it arrives at
validation as bytes that are not valid UTF-8 and is answered `400`.

### One request, one transaction, one locking statement

`BulkPaymentService#call` is the only place `ActiveRecord::Base.transaction` appears, and the
transaction's **first** statement acquires every row it will touch, in one global order:

```sql
SELECT id, uuid, balance_cents FROM firms
WHERE lower(uuid) = ANY($1) ORDER BY id FOR UPDATE
```

This one statement is the whole deadlock-freedom argument, which is why it is handwritten and kept
in the repository verbatim rather than emitted by a query builder whose output could change under a
gem upgrade — taking the correctness argument with it.

- **`ORDER BY id`** is the global lock order. `id` is `bigserial`, so it totally orders every firm,
  and any two requests naming overlapping firms acquire the shared rows in the same sequence. That
  makes a lock cycle *impossible to form*, not merely unlikely. A payer-first ordering would
  deadlock by construction when two firms pay each other.
- **`lower(uuid)`, not `uuid`** — the column is text, so the functional unique index is on
  `lower(uuid)` and this is what uses it instead of falling back to a scan. It is also what lets an
  upper-cased identifier reach the firm it names rather than being reported unknown.
- **One array parameter**, not N placeholders, so the statement text is constant however many firms
  a request names and stays reviewable as the single argument it is. Every value is bound, never
  interpolated.
- **The lock set** is the distinct folded set of the payer plus every payee. A payee named twice —
  in the same case or in different cases — contributes one row.
- **Fewer rows returned than identifiers requested** is how an unknown firm is detected in stage 5.

Both waits are bounded, so a blocked transaction becomes an answerable error rather than a thread
parked forever: `lock_timeout` is 2s and `statement_timeout` is 5s, set on every connection the
application checks out.

### Where things live

```
app/
├── middleware/
│   ├── correlation_id.rb        # the id, at the very top of the stack
│   └── raw_body_gate.rb         # content type, 4 MiB ceiling, raw byte capture
├── controllers/
│   ├── bulk_payments_controller.rb   # stages 2-4; never touches `params`
│   └── errors_controller.rb          # 404, and 405 for the endpoint's path
├── validation/
│   ├── document_reader.rb       # bytes -> parsed document, or a 400 fault
│   ├── contract_validator.rb    # conformance -> 400; settles before any connection
│   ├── business_rules.rb        # self-payment -> 422; the rest need the transaction
│   ├── amount.rb                # exact string -> integer cents, no floats
│   └── fault.rb                 # error code, field path, broken rule
├── services/
│   ├── bulk_payment_service.rb  # THE transaction boundary
│   └── outcome_classifier.rb    # driver error -> 422 / 500 / 503
├── persistence/
│   ├── firm_locker.rb           # the single ordered SELECT ... FOR UPDATE
│   ├── balance_writer.rb        # debit and credit
│   └── payment_writer.rb        # multi-row INSERT with binds
└── observability/
    ├── structured_log.rb        # JSON lines, no database
    └── counters.rb              # per-reason, write-only, decision-free
```

Active Record provides migrations, the connection pool and the test harness. **Every statement that
moves money is handwritten SQL with bound parameters.** There are no models — `app/models` does not
exist.

---

## Testing it against the requirements

```bash
bundle exec rspec                   # everything: 933 examples, 0 failures
bundle exec rspec spec/unit         # amounts, validation, classification — no database
bundle exec rspec spec/requests     # the transport path end to end
bundle exec rspec spec/hostile      # the hostile-input corpus: no input yields a 500
bundle exec rspec spec/integration  # PostgreSQL-backed atomicity
bundle exec rspec spec/concurrency  # real threads: locking and money conservation
```

Nothing is skipped, pending or quarantined. A skipped example is treated as a subject that is not
done, so there are none.

Requirements are traceable by grep: 41 of the 42 spec files name in a header comment the `FR-`,
`SC-` or constitution principle they discharge. (The exception is `spec/integration/seeds_spec.rb`,
which cites `research.md` instead, since what it asserts comes from `docs/challenge.md` rather than
from a numbered requirement.)

```bash
grep -rl 'FR-016c' spec/      # the deadlock-freedom requirement -> the example that proves it
```

[`specs/001-bulk-firm-payments/quickstart.md`](specs/001-bulk-firm-payments/quickstart.md) defines
fourteen validation scenarios covering the requirements end to end. Each maps to a suite, and each
passes on its own as well as within the whole suite:

| # | Scenario | Run |
|---|---|---|
| 1 | The challenge's sample request is applied exactly | `spec/integration/sample_request_spec.rb` |
| 2 | No float touches money | `spec/unit/amount_spec.rb` |
| 3 | An unaffordable request changes nothing | `spec/integration/insufficient_funds_spec.rb` |
| 4 | Concurrent requests never overdraw and never deadlock | `spec/concurrency` |
| 5 | No caller input produces a `500` | `spec/hostile/no_five_hundred_spec.rb` |
| 5a | Every JSON edge case produces its stated status | `spec/hostile/json_edge_cases_spec.rb` |
| 5b | Letter case in an identifier never changes an outcome | `spec/integration/firms_schema_spec.rb`, `firm_locker_spec.rb` |
| 6 | Every refusal returns the status the contract names | `spec/requests/transport_gate_spec.rb`, `routing_spec.rb`, `request_limits_spec.rb` |
| 7 | Business-rule denials are indistinguishable | `spec/requests/denial_indistinguishability_spec.rb` |
| 8 | A `400` tells the caller what to fix | `spec/requests/bad_request_body_spec.rb` |
| 9 | Correlation ids behave | `spec/requests/correlation_id_spec.rb` |
| 10 | An indeterminate outcome is reported as indeterminate | `spec/integration/indeterminate_outcome_spec.rb` |
| 11 | The admissible total cannot overflow | `spec/unit/amount_spec.rb` |
| 12 | A payee at the storage ceiling is denied, not overflowed | `spec/integration/payee_ceiling_spec.rb` |

---

## Departures from the schema in `docs/challenge.md`

The challenge specifies two tables. This implementation changes four things about them. Each is
listed with the requirement that forced it, because a schema that silently disagrees with the brief
is worse than one that disagrees out loud.

### `payments.batch_id` — a column the challenge does not have

**Type** `uuid`, `NOT NULL`, with an index.

Added by FR-018c. When a request's outcome is genuinely unknown — the commit was issued and the
connection then died — there has to be a way to find every row that one request wrote, together.
`batch_id` is that way: the service generates one per request, all rows of a request carry it, and
rows of different requests never do. It is generated server-side and is never derived from, and can
never collide with, anything a caller sends (FR-018d).

It is a grouping key, not a foreign key. The bulk payment request is deliberately not stored as an
entity, so there is no table for it to point at.

### `firms.balance_cents` — widened from `INTEGER` to 64-bit

**Type** `bigint`, `NOT NULL`.

Required by FR-004a. The challenge writes `INTEGER`, which on PostgreSQL is 32-bit and tops out at
$21,474,836.47. A firm's balance accumulates, so a four-byte balance is a ceiling the platform would
eventually hit on ordinary use rather than on abuse. The per-payment limit stays at the 32-bit
maximum; it is the stored balance that needed the room.

### `payments.amount_cents` — widened from `INTEGER` to 64-bit

**Type** `bigint`, `NOT NULL`.

Required by FR-004a, for consistency with the balance it moves. A single payment is still bounded at
2,147,483,647 cents by the contract, so the extra width is never used by an admitted request. It is
there so that arithmetic on the money path has no narrower step than the balance it writes to.

### `UNIQUE INDEX (lower(uuid))` — a constraint the challenge does not have

Required by FR-001a, which makes a firm's public identifier unique case-insensitively.

A plain `UNIQUE (uuid)` would be wrong. `uuid` is a `TEXT` column, not PostgreSQL's native `uuid`
type, so `3F1C9A2E-...` and `3f1c9a2e-...` are two distinct values and a plain index would admit
them as two firms sharing one public identity — which makes a payment's destination ambiguous. The
functional index forbids that.

The column stays `TEXT` rather than becoming a native `uuid`, on purpose: a `uuid` column turns a
malformed identifier from a caller into a database error, and a database error on the request path
is a caller-triggered `500`, which FR-009b forbids outright.

**The folding reaches past the index.** Case-insensitive identity is a correctness rule inside one
request, not just a storage rule: it governs the self-payment check, the set of rows locked, and the
credit map. **Stored text is never normalized** — an identifier is stored exactly as the caller
spelled it.

---

## If an outcome is unknown: reconcile, do not retry

A `500` from this service means exactly one thing: the request's outcome is genuinely
indeterminate. The commit was issued and the service did not learn whether it landed. It does not
mean "something went wrong" and it does not mean "try again".

**There is no idempotency in this service.** A repeated request is a second request. A caller that
retries after a `500` may pay twice, and nothing in the platform will notice or prevent it.

So an unknown outcome is resolved by **reconciling, not by retrying**:

1. Take the correlation id from the caller's report — it is on the response and on every log line.
2. Find the log line carrying it. The line for an indeterminate outcome carries the `batch_id`.
3. Look up `payments` by that `batch_id`. Either the request's rows are all there or none are; the
   whole request was one transaction, so there is no third case.
4. Check the payer's balance against those rows. If the rows are present and the balance moved, the
   request was applied and a retry would pay twice. If no rows carry that `batch_id`, nothing was
   applied and the request may be sent again.

`503` is different, and is safe to retry: the platform returns it only where it has established that
nothing was written.

The indeterminate-outcome marker is a log entry and a counter, never a database row. That is
deliberate — the database being unreachable is the expected cause of the outcome being unknown, so
recording the fact in the database would be recording it in the one place that may be gone.

---

## Caller-observable constraints

Four limits, and **they are independent of one another. Satisfying one is no guarantee of satisfying
another.**

| Constraint | Limit | Refusal |
|---|---|---|
| Amount per payment | 2,147,483,647 cents ($21,474,836.47) | `400` |
| Payments per request | at least 1, at most 1,000 | `400` |
| Description length | 500 Unicode **code points** | `400` |
| Request body size | 4 MiB (4,194,304 bytes) | `413` |

Some detail on each:

- **The amount** is a JSON **string**, with at most two decimal places, always positive —
  `"1200.75"`, `"300"`. It is never a JSON number; sending one is a `400`, as shown above. It is
  converted to whole cents exactly, by decomposing the string; no floating-point value touches the
  money path at any point.
- **The payment count** bounds how long one request holds the payer's row lock. 1,001 payments is
  `400`; exactly 1,000 is processed.
- **A description** is counted in code points, not bytes and not UTF-16 units: a non-BMP character
  supplied as an escaped surrogate pair counts as one. It must hold at least one non-whitespace
  character, and may contain neither `U+0000` nor `U+FFFD`. Tabs and newlines are legitimate content
  and a description may be multi-line — but as JSON requires, a newline must arrive escaped as
  `\n`; a raw newline inside a JSON string makes the document invalid and is answered `400` as a
  parse failure. Text is stored exactly as submitted, never trimmed or normalized.
- **The body ceiling** is enforced before any field is examined, and without reading the body to its
  end.

### Why the four being independent matters

The field limits bound how much description text one request may carry — 1,000 payments by 500 code
points — but **they do not bound the bytes on the wire**, because that depends on how those code
points are encoded. A request sitting at the field limits occupies anywhere from **about 2 MB**, at
four bytes per character, to **roughly 6.1 MB**, where every code point arrives as an escaped
surrogate pair costing twelve bytes. The field limits therefore yield a *range*, not a ceiling.

The 4 MiB ceiling is set **separately and independently** of those limits. It is not derived from
them and it does not accommodate their worst case. The consequence is concrete and intended:

> A request that satisfies the per-payment limit, the 1,000-payment limit and the 500-code-point
> description limit **all at once** is refused with `413` by the size gate, before any field is
> looked at — because at 1,000 payments of 500 non-BMP code points it is roughly 6.1 MB, well over
> the 4 MiB ceiling.

That is the platform working as specified, not a defect. The suite asserts it rather than reasoning
about it: a maximal request of 6,099,071 bytes (5.82 MiB) is refused after 4,259,840 bytes have been
read, with the remainder never drained.

### The correlation id

Send `X-Request-ID` and it is echoed back, provided it is 1 to 128 printable-ASCII characters.
Anything else — absent, longer, or carrying any character outside printable ASCII — is **replaced**
by a generated id, silently, and the request proceeds on its merits. A bad diagnostic header never
fails a request. The id is echoed on every response without exception, at every status.

### What a refusal tells you

- **`400`** carries a body naming what to fix: a machine-readable `error` code, the `field` path, and
  the broken `rule` in prose. The submitted value is never echoed back.
- **`422`** carries **no body at all**. Every business-rule denial looks identical from outside.
  The reason exists only in the log. This is deliberate: a distinguishable denial is a probe into
  another firm's balance.
- No response body or header ever carries an identifier of stored data — not `batch_id`, not a row
  id, not a count of rows written. The route from a caller's report back to its rows is the log.

---

## Declared gaps — what this service does not do

Out of scope, by decision rather than by oversight:

- **Idempotency and duplicate-submission handling.** Explicitly withdrawn. A repeated request is a
  second request, and a caller that retries after an unknown outcome may pay twice. This is an
  accepted property of this scope, not an unstated gap. See the reconciliation section above.
- **Authentication and authorisation** of the caller. There is none. Anyone who can reach the
  endpoint can move any firm's money.
- **Firm creation, balance top-up, withdrawal, or any money movement other than firm-to-firm bulk
  payment.**
- **Reversal, refund, cancellation or amendment** of a payment once recorded. A payment row is
  written once and never updated or deleted.
- **Listing, searching or reporting** on payments or balances. There is no read endpoint.
- **Storing the bulk payment request itself** as an entity with a status. Only the resulting payment
  rows are retained, grouped by `batch_id`.
- **Multi-currency support.** Everything is US cents.
- **Rate limiting and quotas.** Nothing limits how many requests a caller may send — which matters
  more than it looks, because denials are silent and therefore cheap to probe with.

---

## Decisions that were derived, not handed down

These were not stated by the operator or by the specification. Each is the narrowest reading
consistent with the stated requirements, and each is written here so it can be **corrected** rather
than discovered in the code. `specs/001-bulk-firm-payments/research.md` carries the full reasoning
for each.

| Decision | What was derived |
|---|---|
| **The 4 MiB body ceiling** | The figure itself. Raising it above about 6.2 MB would make every request at the field limits admissible — which has not been asked for |
| **Correlation id bound** | 128 characters and the printable-ASCII set: the narrowest limits accommodating a UUID and common trace-id formats |
| **One fault per response** | Within a validation stage, only the **first** fault in document order is reported, not a list |
| **`404` and `405`** | Left to Rails routing rather than moved into the request gate |
| **Stored identifiers** | Not normalized — the folding governs comparison only, never storage |
| **Folding applied twice** | `lower()` in PostgreSQL and `String#downcase` in Ruby are both used; a UUID's textual form is ASCII hex, so the two agree |
| **A replaced correlation id** | The substitution is silent to the caller, but it is logged, so an operator chasing a reported id can see that it was replaced |
| **`PG::QueryCanceled`** | A statement timeout is classified by the commit-issued flag like any other error: `503` before the commit is issued, `500` during it |
| **Log format** | JSON lines rather than prose, so the suite asserts on a parsed field rather than a message substring |
| **Concurrency test isolation** | The concurrency suite runs with transactional fixtures **off**, cleaning by truncation, because threads driving overlapping requests need independent connections |
| **An unknown firm identifier** | Classified `422`, not `400`: the request parses and is understood, the platform just will not carry it out |

One more, recorded because it costs something: **an unknown field is answered `400`**, as a contract
violation, so a caller who misspells a field learns it from the `400` body. Earlier drafts classified
it `422`, which would have made a typo indistinguishable from insufficient funds; it was moved
because an unknown field discloses nothing about stored data.

---

## AI conversation logs

[`docs/challenge.md`](docs/challenge.md) asks for the unedited logs of conversations with the LLM —
the raw back-and-forth, not cleaned up or summarized — and this project's constitution makes
retaining them verbatim an obligation rather than a courtesy.

They are under **[`docs/ai-logs/`](docs/ai-logs/)**: four sessions in six files — two were continued
after a compaction — rendered for reading, with the transcripts exactly as the editor stored them
kept alongside in `docs/ai-logs/raw/`. Nothing either side said is summarized, cleaned, reordered or
left out. [`docs/ai-logs/README.md`](docs/ai-logs/README.md) says what each file covers and names
the one category of content the rendering leaves out — the editor's own injected boilerplate, which
`raw/` preserves anyway.

---

## How the correctness claims are backed

Every claim above is asserted by an executing example, not by review. The suite is **933 examples,
0 failures**, with nothing skipped, pending or quarantined.

Four properties were treated as unknown until a test demonstrated them, rather than taken from
documentation:

1. **The JSON edge cases**, run against the live endpoint — 43 cases, including the ones that must be
   *accepted*. The `json` gem's duplicate-key default has changed across versions and its changelog
   is silent on trailing data and invalid UTF-8, so the installed version's actual behaviour is
   pinned by execution (it reports **json 3.2.0**).
2. **That PostgreSQL acquires row locks in `ORDER BY` order** under the plan the optimiser actually
   chooses. The entire deadlock-freedom argument rests on it, so two firms paying each other
   concurrently is the evidence rather than the reasoning.
3. **That the assembled middleware stack holds no body parser and no decompressor**, asserted against
   the real stack rather than against the configuration intended to produce it.
4. **Case-insensitive identifier handling end to end** — not just that the index refuses two firms
   differing only in case, but that folding governs the self-payment check, the lock set and the
   credit map.

The discharge of all four, naming the example and the run for each, is recorded in the Constitution
Check of [`plan.md`](specs/001-bulk-firm-payments/plan.md).

---

## p.s.

- I can say that result is good enough. I also used this challenge as a chance to test approach with
  speckit. I'd say that result isn't production ready, however that was good opportunity to explore
  new AI first development approach.

- I spent approx 1.5 calendar days of work on it (around 12h). That amount of time comes from working with
  not exactly my stack + new for me approach to AI development
