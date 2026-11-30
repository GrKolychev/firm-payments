require 'securerandom'

# Principle V, research.md section 8, stage 5 of research.md section 4.
#
# **The** transaction boundary: the only place ActiveRecord::Base.transaction
# appears in this application, which the service spec asserts by scanning the
# files rather than by trusting this comment. One request is one transaction,
# wholly applied or wholly denied.
#
# The statements run in the order research.md section 8 fixes, and the first of
# them is the ordered lock. Everything decidable without stored data has already
# been decided by the time this is called: stages 1 to 4 ran before any
# connection was checked out.
class BulkPaymentService
  # data-model.md: a credit that would take a balance above the 64-bit maximum
  # denies the whole request (FR-013a). Checked in Ruby against the value read
  # under the lock, before the UPDATE is issued, so the ceiling is never reached
  # and no database error occurs on the money path.
  MAX_BALANCE_CENTS = 9_223_372_036_854_775_807

  Outcome = Struct.new(:status, :reason, :batch_id) do
    def applied? = status == :applied
    def denied? = status == :denied
    def indeterminate? = status == :indeterminate
    def retry_safe? = status == :retry_safe

    # True for the two outcomes that are failures rather than decisions.
    def failed? = indeterminate? || retry_safe?
  end

  def self.call(validated, correlation_id:) = new(validated, correlation_id).call

  def initialize(validated, correlation_id)
    @validated = validated

    # Carried in so every log line this service writes can be matched to the
    # caller's report (FR-019). The service does not know about the request
    # otherwise, and should not.
    @correlation_id = correlation_id

    # FR-018b. Set only once a commit that would *persist money* has been
    # issued, which is the question FR-018b actually asks: 503 is permitted only
    # where the platform establishes that nothing was written. A denial writes
    # nothing, so a commit failure after one is still retry-safe.
    @commit_issued = false

    # Generated here, one per request, never derived from and never collidable
    # with anything a caller sent (FR-018d). FR-018c's guarantee — one batch_id
    # identifies exactly one request — cannot hold for a value a caller controls.
    @batch_id = SecureRandom.uuid
  end

  def call
    outcome = nil

    begin
      ActiveRecord::Base.transaction do
        outcome = apply

        # The last thing in the block: the next thing ActiveRecord does is
        # issue COMMIT, so an error arriving after this point is one the
        # platform cannot resolve by itself.
        @commit_issued = outcome.applied?
      end
    rescue StandardError => e
      # One place decides 500 against 503 (research.md §9), from the flag rather
      # than from the shape of the error.
      failure = Outcome.new(OutcomeClassifier.classify(e, commit_issued: @commit_issued),
                            nil, batch_id)

      # FR-018a. The marker goes through the log and the counters and nowhere
      # else: a database-backed marker is prohibited, because the database being
      # unreachable is the expected cause of the outcome being unknown. This
      # call therefore cannot touch a connection, and must not.
      record(failure)

      return failure
    end

    # Outside the transaction on purpose. The log and the counters never depend
    # on the database (FR-018a), and recording after the boundary keeps it that
    # way even when the transaction is the thing that failed.
    record(outcome)

    outcome
  end

  private

  attr_reader :validated, :batch_id, :correlation_id, :commit_issued

  # research.md section 10: every request produces one line, carrying the
  # correlation id, the outcome, and - for an accepted request - the batch_id,
  # so one lookup leads from a caller's id to its rows (FR-018d).
  #
  # The description is deliberately not among the fields. It may contain a
  # newline, and writing caller-controlled text into a log would let a caller
  # forge entries (FR-002d).
  def record(outcome)
    StructuredLog.emit(
      correlation_id: correlation_id,
      outcome: outcome.status.to_s,
      reason: outcome.reason&.to_s,
      # Carried for an accepted request so one lookup leads to its rows
      # (FR-018d), and for an indeterminate one because that is the *only* route
      # left to establishing what actually happened (FR-018c). Omitted for a
      # retry-safe failure, where nothing can have been written, and for a
      # denial, where nothing was.
      batch_id: (outcome.batch_id if outcome.applied? || outcome.indeterminate?)
    )

    # Write-only, and after the decision has already been made. Nothing here is
    # ever read back while deciding anything (Principle V).
    Counters.record(outcome.reason) if outcome.denied?

    # A dedicated counter per failure kind, so an operator can see an
    # indeterminate outcome without reading the log (FR-018a).
    Counters.record(outcome.status) if outcome.failed?
  end

  def apply
    # Statement 1: the lock, first and single.
    identifiers = FirmLocker.lock_set(validated.payer_firm_uuid, payee_uuids)
    rows = FirmLocker.lock(identifiers)

    # Statement 2: fewer rows than distinct identifiers means a firm does not
    # exist. Checked before anything is read from the set, so an unknown firm
    # never reaches a balance comparison.
    return denied(:unknown_firm) if rows.length < identifiers.length

    by_identifier = rows.index_by { |row| FirmLocker.fold(row['uuid']) }
    payer = by_identifier.fetch(FirmLocker.fold(validated.payer_firm_uuid))

    # Statement 3: integer comparisons in Ruby on values read under the lock.
    # The payer's balance comes from this locked set, never from an earlier
    # unlocked read that a concurrent request could have invalidated.
    total = validated.payments.sum(&:cents)
    return denied(:insufficient_funds) if payer['balance_cents'] < total

    credits = credit_map
    return denied(:payee_ceiling) if any_payee_at_ceiling?(credits, by_identifier)

    write(payer, total, credits, by_identifier)

    Outcome.new(:applied, nil, batch_id)
  end

  # Statements 4, 5 and 6.
  def write(payer, total, credits, by_identifier)
    BalanceWriter.debit(firm_id: payer['id'], cents: total)

    # Ordered by firm id, the same global order the lock used. Not required for
    # correctness — every row is already locked — but it keeps the write order
    # reviewable against the lock order rather than left to hash iteration.
    credits
      .sort_by { |identifier, _| by_identifier.fetch(identifier)['id'] }
      .each do |identifier, cents|
        BalanceWriter.credit(firm_id: by_identifier.fetch(identifier)['id'], cents: cents)
      end

    PaymentWriter.insert(
      payer_firm_id: payer['id'],
      batch_id: batch_id,
      rows: validated.payments.map { |payment|
        PaymentWriter::Row.new(
          by_identifier.fetch(FirmLocker.fold(payment.payee_firm_uuid))['id'],
          payment.cents,
          payment.description
        )
      }
    )
  end

  def payee_uuids = validated.payments.map(&:payee_firm_uuid)

  # Keyed on the folded identifier (FR-001a), so a payee named twice — in the
  # same case or in different cases — receives one UPDATE carrying the sum,
  # while two separate payment rows are still written.
  def credit_map
    validated.payments.each_with_object(Hash.new(0)) do |payment, map|
      map[FirmLocker.fold(payment.payee_firm_uuid)] += payment.cents
    end
  end

  def any_payee_at_ceiling?(credits, by_identifier)
    credits.any? do |identifier, cents|
      by_identifier.fetch(identifier)['balance_cents'] + cents > MAX_BALANCE_CENTS
    end
  end

  # Nothing has been written at any point a denial can be reached, so the
  # transaction has nothing to roll back — it only releases the locks. The
  # service spec asserts that directly, for every stage 5 reason.
  def denied(reason) = Outcome.new(:denied, reason, batch_id)
end
