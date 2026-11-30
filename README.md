# Bulk Firm Payments

A web service that receives bulk payment requests from a single firm: one firm pays many firms in
one request, and the request is applied in full or not at all.

`POST /bulk_payments` is the only endpoint. A request is accepted with `201` and an empty body, or
refused. Nothing partial is ever applied.

The feature's specification, plan, research notes, data model and contract live under
[`specs/001-bulk-firm-payments/`](specs/001-bulk-firm-payments/); the original brief is
[`docs/challenge.md`](docs/challenge.md).

## Running it

Everything runs inside the devcontainer. Ruby, Rails, the suite and PostgreSQL are all in the
container; nothing is installed on, or run against, the host.

```bash
bin/setup                    # bundle install, create and migrate the development and test databases
bin/rails db:seed            # the three firms of docs/challenge.md
bin/rails server -b 0.0.0.0
bundle exec rspec            # the whole suite
```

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
maximum (see the caller-observable constraints below); it is the stored balance that needed the room.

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
functional index forbids that, and the lookup is written `WHERE lower(uuid) = ANY($1)` so it uses
the index rather than falling back to a scan.

The column stays `TEXT` rather than becoming a native `uuid`, on purpose: a `uuid` column turns a
malformed identifier from a caller into a database error, and a database error on the request path
is a caller-triggered `500`, which FR-009b forbids outright.

**The folding reaches past the index.** Case-insensitive identity is a correctness rule inside one
request, not just a storage rule. The self-payment check compares folded identifiers, so a payer
`ABC...` paying a payee `abc...` is a self-payment and the whole request is denied. The set of rows
locked is folded, so a payee named twice in different cases contributes one row. The credit map is
keyed on the folded identifier, so that payee receives one `UPDATE` carrying the sum of both
payments — while two separate payment rows are still written.

**Stored text is never normalized.** The folding governs comparison only. An identifier is stored
exactly as the caller spelled it.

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
  `"1200.75"`, `"300"`. It is never a JSON number. It is converted to whole cents exactly, by
  decomposing the string; no floating-point value touches the money path at any point.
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
- **`422`** carries **no body at all**. Every business-rule denial looks identical from outside —
  insufficient funds, an unknown payee, a self-payment. The reason exists only in the log. This is
  deliberate: a distinguishable denial is a probe into another firm's balance.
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
- **Rate limiting and quotas.** FR-013 sets a minimum of one payment per request and FR-013b a
  maximum of 1,000, but nothing limits how many requests a caller may send — which matters more than
  it looks, because denials are silent and therefore cheap to probe with.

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
violation. A caller who misspells a field therefore learns it from the `400` body. Earlier drafts
classified it `422`, which would have made a typo indistinguishable from insufficient funds; it was
moved because an unknown field discloses nothing about stored data.

---

## AI conversation logs

[`docs/challenge.md`](docs/challenge.md) asks for the unedited logs of conversations with the LLM —
the raw back-and-forth, not cleaned up or summarized — and this project's constitution makes
retaining them verbatim an obligation rather than a courtesy.

They belong under **`docs/ai-logs/`**, one file per session, verbatim: not summarized, not cleaned,
not reordered, nothing elided.

---

## How the correctness claims are backed

Every claim above is asserted by an executing example, not by review. The suite is **904 examples,
0 failures**, with nothing skipped, pending or quarantined — a skipped example is treated as a
subject that is not done.

Four properties were treated as unknown until a test demonstrated them, rather than taken from
documentation:

1. **The JSON edge cases**, run against the live endpoint — 43 cases, including the ones that must be
   *accepted*. The `json` gem's duplicate-key default has changed across versions and its changelog
   is silent on trailing data and invalid UTF-8, so the installed version's actual behaviour is
   pinned by execution.
2. **That PostgreSQL acquires row locks in `ORDER BY` order** under the plan the optimiser actually
   chooses. The entire deadlock-freedom argument rests on it, so two firms paying each other
   concurrently is the evidence rather than the reasoning.
3. **That the assembled middleware stack holds no body parser and no decompressor**, asserted against
   the real stack rather than against the configuration intended to produce it.
4. **Case-insensitive identifier handling end to end** — not just that the index refuses two firms
   differing only in case, but that folding governs the self-payment check, the lock set and the
   credit map.
