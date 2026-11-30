# FR-016a, FR-016b, FR-001a, research.md sections 6 and 8.
#
# The transaction's first and only locking statement, written by hand and kept
# in the repository verbatim. The constitution requires the lock to be the
# transaction's first statement and to acquire every row in one global order;
# that is a property of a specific statement, so the statement belongs here
# rather than being emitted by a query builder whose output could change with a
# gem upgrade — taking the correctness argument with it.
#
# On the transaction path. Every value is bound, never interpolated.
module FirmLocker
  # `ORDER BY id` is the global lock order. `id` is bigserial, so it totally
  # orders every firm, and any two requests naming overlapping firms acquire the
  # shared ones in the same sequence — which is what makes a cycle impossible to
  # form rather than merely unlikely.
  #
  # `lower(uuid)` rather than `uuid`: the column is text, so the functional
  # unique index is on lower(uuid) and this is what uses it instead of falling
  # back to a scan. It is also what lets an upper-cased identifier reach the firm
  # it names, rather than a firm that exists being reported unknown (FR-001a).
  SQL = 'SELECT id, uuid, balance_cents FROM firms ' \
        'WHERE lower(uuid) = ANY($1) ORDER BY id FOR UPDATE'

  module_function

  # The distinct folded set of the payer plus every payee (FR-016b). Defined
  # here, beside the statement that consumes it, so the folding rule has exactly
  # one definition: a second one in the service could drift from this and the
  # drift would be a correctness bug, not a style difference.
  #
  # The payer never appears among the payees in practice, because FR-012 denies
  # that request before the transaction opens — but `uniq` would absorb it
  # anyway, so this is not load-bearing on that rule.
  def lock_set(payer_firm_uuid, payee_firm_uuids)
    ([ payer_firm_uuid ] + payee_firm_uuids).map { |uuid| fold(uuid) }.uniq
  end

  def fold(identifier) = identifier.to_s.downcase

  # Normally given the output of `lock_set`, but it folds again rather than
  # trusting that. Folding an already-folded identifier is free, and the failure
  # it rules out is the worst-behaved one in this feature: an unfolded
  # identifier matches no row, so a firm that exists is reported unknown, and
  # FR-011 makes that denial silent — the caller could never find out why. A
  # saved `downcase` is not worth a footgun of that shape.
  #
  # Returns one row per firm that exists, so fewer rows than identifiers is how
  # the service detects an unknown firm in stage 5.
  def lock(identifiers)
    folded = identifiers.map { |identifier| fold(identifier) }

    ActiveRecord::Base.connection.exec_query(SQL, 'lock firms', [ array_bind(folded) ]).to_a
  end

  # One array parameter rather than N placeholders, so the statement text is
  # constant however many firms a request names and stays reviewable as the
  # single correctness argument it is.
  def array_bind(identifiers)
    type = ActiveRecord::ConnectionAdapters::PostgreSQL::OID::Array.new(
      ActiveRecord::Type::String.new
    )

    ActiveRecord::Relation::QueryAttribute.new('uuids', identifiers, type)
  end
end
