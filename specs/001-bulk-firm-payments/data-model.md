# Phase 1 Data Model: Bulk Firm Payments

**Date**: 2026-11-29 | **Plan**: [plan.md](./plan.md) | **Spec**: [spec.md](./spec.md)

Two persisted tables, both from `docs/challenge.md`, with three deviations that the specification
requires and FR-020 obliges the README to explain. Everything else in this feature is in-memory and
lives only for the duration of one request.

---

## Persisted entities

### `firms`

The challenge's table, with `balance_cents` widened.

| Column | Type | Null | Notes |
|---|---|---|---|
| `id` | `bigserial` PK | no | Internal identifier. Also the global lock order (FR-016a) |
| `name` | `text` | no | Firm name |
| `balance_cents` | `bigint` | no | Balance in whole US cents. **Deviation** — the challenge writes `INTEGER`; FR-004a widens it to 64-bit |
| `uuid` | `text` | no | Public identifier used in requests. Stays `TEXT` per the challenge — see research.md §6. Unique **case-insensitively** — see below |

**Constraints**

- `CREATE UNIQUE INDEX … ON firms (lower(uuid))` — FR-001a. A plain `UNIQUE (uuid)` would be wrong:
  the column is text, not a native `uuid`, so `3F1C9A2E-…` and `3f1c9a2e-…` are distinct values and
  a plain index would admit them as two firms sharing one public identity, making a payment's
  destination ambiguous. The functional index forbids that, and the lookup is written
  `WHERE lower(uuid) = ANY($1)` so it uses this index rather than falling back to a scan.
  `lower()` is deterministic here because a UUID's textual form is ASCII hex.
- `CHECK (balance_cents >= 0)` — FR-016, enforced where it is true for every instance at once.
  Defence in depth behind the lock, not a substitute for it; if it ever fires, a bug exists and the
  request becomes an error rather than a silent overdraft.

**Why the folding reaches past the index.** Case-insensitive identity has three consequences inside
one request, each of which is a correctness rule and not an optimisation (FR-001a):

- the self-payment check of FR-012 compares folded identifiers, so a payer `ABC…` paying a payee
  `abc…` is a self-payment and the whole request is denied;
- the distinct lock set of FR-016b is folded, so a payee named twice in different cases contributes
  one row;
- the credit map is keyed on the folded identifier, so that payee receives one `UPDATE` carrying
  the sum of both payments, while two separate payment rows are still written.

**Validation rules**

- `balance_cents` is read, compared and written only as an integer. No code path converts it to a
  float (Principle IV).
- A credit that would take `balance_cents` above the 64-bit maximum denies the whole request
  (FR-013a) — checked in Ruby against the value read under the lock, before the `UPDATE` is
  issued, so the ceiling is never reached and no database error occurs on the money path.

**No state transitions.** A firm has one mutable attribute, its balance, and no lifecycle.

---

### `payments`

The challenge's table, with `amount_cents` widened and `batch_id` added.

| Column | Type | Null | Notes |
|---|---|---|---|
| `id` | `bigserial` PK | no | Payment identifier |
| `payer_firm_id` | `bigint` FK → `firms.id` | no | The paying firm |
| `payee_firm_id` | `bigint` FK → `firms.id` | no | The receiving firm |
| `amount_cents` | `bigint` | no | Amount in whole US cents, strictly positive |
| `description` | `text` | **yes** | Stored exactly as submitted — never trimmed, stripped or normalized (FR-002b). Nullable: the challenge's schema does not mandate `NOT NULL`, and the contract already makes the field required with at least one non-whitespace character, so no row can reach storage without one |
| `batch_id` | `uuid` | no | **Deviation** — added by FR-018c. The request that created this row |

**Constraints**

- `CHECK (amount_cents > 0)` — FR-003; an amount is positive by the time it reaches storage.
- `CHECK (payer_firm_id <> payee_firm_id)` — FR-012, which denies such a request long before the
  transaction opens. The constraint exists so the table cannot hold a row the platform says is
  impossible.
- `INDEX (batch_id)` — the reconciliation lookup FR-018c exists for: after an indeterminate
  outcome, find every row of one request together.

---

## Which constraints are load-bearing

Everything in the two tables above beyond what `docs/challenge.md` writes is either enforcing a
rule nothing else can enforce, or restating one that receipt-time validation already guarantees.
The distinction matters under Principle II and when reading a failure: a load-bearing constraint
firing is the system working, whereas a restating constraint firing means a bug upstream of it.

**Load-bearing** — remove these and a requirement becomes unenforceable:

| Constraint | Why nothing else can do it |
|---|---|
| `UNIQUE INDEX (lower(uuid))` | FR-001a. Uniqueness across *all* rows is not decidable in application code without a race. The folding is what makes it correct for a text column |
| `CHECK (balance_cents >= 0)` | FR-016. The one thing that must never happen, true across every instance at once, independent of whether the lock ordering is right |

**Restating a validated invariant** — kept deliberately, as the table documenting what it may hold,
and expected never to fire:

| Constraint | Already guaranteed by |
|---|---|
| `CHECK (amount_cents > 0)` | the amount regex and positivity check at receipt (FR-003) |
| `CHECK (payer_firm_id <> payee_firm_id)` | FR-012, decided before the transaction opens |
| `batch_id NOT NULL` | the service generates one per request (FR-018d) |
| FK on `payer_firm_id`, `payee_firm_id` | the ids come from rows read under lock in the same transaction |

**Deliberately absent**: `description NOT NULL`. The challenge's schema does not mandate it and the
contract already requires the field with at least one non-whitespace character, so it would restate
a guarantee twice over without the column documenting anything the contract does not.

If one of the restating constraints ever fires in production, treat it as evidence that validation
was bypassed, not as the rule working as intended.

**Validation rules**

- `description` is at most 500 Unicode **code points** — a non-BMP character supplied as a
  surrogate escape pair counts as one — holds at least one non-whitespace character, and contains
  neither NUL nor U+FFFD (FR-002a, FR-002b). Those two are the only forbidden characters: tabs and
  newlines are legitimate content and a description may be multi-line. All three rules are decided
  at receipt, before any balance is read, and a violation is 400.
- Forbidding NUL is not decoration. PostgreSQL `text` cannot hold `U+0000`, so admitting one would
  turn caller input into a database error on the money path — which is how a 500 would escape
  FR-009b. Forbidding U+FFFD means its presence in stored data always indicates a lossy decode
  rather than possibly being content a caller typed.
- A description never appears in a log line (FR-002d). Now that it may contain a newline, writing
  one into a log would let a caller forge log entries — the hazard FR-019a guards against for the
  correlation id.
- `batch_id` is generated by the service, one per request, never derived from and never collidable
  with anything a caller sends (FR-018d). All rows of one request share it; rows of different
  requests never do.
- Rows are inserted only as part of an accepted request, in the same transaction as the balance
  changes (FR-014). There is no state in which a payment row exists without its balance movements.

**No state transitions.** A payment row is written once and never updated, reversed or deleted —
reversal and amendment are out of scope.

---

## Relationships

```text
firms 1 ──< payments (payer_firm_id)
firms 1 ──< payments (payee_firm_id)

payments ──┐
           ├─ grouped by batch_id ─→ the one request that created them
payments ──┘
```

`batch_id` is a grouping key, not a foreign key: the bulk payment request is deliberately not
stored as an entity (Out of Scope), so there is no table for it to reference. The group is the only
persistent trace a request leaves.

---

## In-memory entities

These exist for the duration of one request and are never persisted. They are listed because the
specification names them as entities and because the seam between them is where the refusal classes
are decided (research.md §4).

### Bulk payment request (parsed document)

One `payer_firm_uuid` and an ordered list of payments, each carrying `amount`, `payee_firm_uuid`
and `description`. Decided as one unit: wholly applied, wholly denied, or wholly rejected.

**Document-level rules**

The refusal class follows the operator's line of 2026-11-29: **400** where the document is not in
accordance with the contract, **422** where it conforms but a business rule denies it. See
research.md §4, and §4a for the two rules this moved out of 422.

| Rule | Limit | Refusal | Class |
|---|---|---|---|
| Root is an object; no duplicate keys; depth ≤ contract shape; no trailing data; valid UTF-8 | — | 400 (FR-009f) | contract |
| Fields defined by the contract | exactly `payer_firm_uuid`, `payments` | unknown field → **400** (FR-013c, as corrected) | contract |
| Payments present | at least 1 | empty list → **400** (FR-013, as corrected) | contract |
| Payments count | at most 1,000 | more → 400 (FR-013b) | contract |
| Payer is not a payee | — | violated → 422 (FR-012) | business |

**Per-payment rules**

| Field | Rule | Refusal | Class |
|---|---|---|---|
| `amount` | JSON string matching `(0\|[1-9][0-9]*)(\.[0-9]{1,2})?`, value > 0 | violated → 400 (FR-003) | contract |
| `amount` | ≤ 2,147,483,647 cents | exceeded → 400 (FR-004b) | contract |
| `payee_firm_uuid` | JSON string | wrong type/absent → 400 | contract |
| `payee_firm_uuid` | names a firm on the platform | unknown → 422 | business |
| `description` | JSON string, 1–500 code points, ≥1 non-whitespace, no NUL, no U+FFFD | violated → 400 (FR-002a, FR-002b) | contract |
| fields | exactly the three above | unknown field → **400** (FR-013c, as corrected) | contract |

**Derived values**

- Each `amount` converts to integer cents exactly, by string decomposition (research.md §5).
- The request total is the integer sum of those cents. FR-004c bounds it at 2,147,483,647,000 —
  1,000 × the per-payment limit — more than six orders of magnitude below the 64-bit ceiling, so an
  admitted request's total cannot overflow when summed or debited. This bound is asserted by a test,
  not inferred from the arithmetic.
- The **lock set** is the distinct firm identifiers the request names, compared case-insensitively
  (FR-001a): the payer plus every distinct payee (FR-016b). A payee named twice — in the same case
  or in different cases — contributes one row; the payer never appears among the payees, because
  FR-012 denies that request before the transaction opens.
- The **credit map** sums the cents addressed to each distinct payee, keyed on the folded
  identifier, so a payee named twice is credited once with the sum while two separate payment rows
  are written (US1 scenario 3).

### Correlation id

The caller's `X-Request-ID`, adopted when it is 1–128 printable-ASCII characters, generated
otherwise (FR-019, FR-019a). Echoed on every response without exception and present on every log
line. Carries no information about stored data, so it may leave the service — it is the only
identifier that may.

### Indeterminate-outcome marker

A log entry carrying the correlation id and the `batch_id`, plus an increment of a dedicated
counter. Deliberately not a database row: the database being unreachable is the expected cause of
the outcome being unknown (FR-018a).

---

## What never leaves the service

Stated here because it is a data rule, not only a response rule: **no identifier of stored data
appears in any response body or header**. Not `batch_id`, not `firms.id`, not `payments.id`, not a
count of rows written. A 201 is an empty acknowledgement, a 422 is a bare status, and both carry
only the correlation id (FR-011). The route from a caller's report back to its rows is the log:
correlation id → log line → `batch_id` → the payment rows (FR-018d).
