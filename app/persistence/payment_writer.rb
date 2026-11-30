# research.md section 8 statement 6, data-model.md `payments.*`, FR-002b,
# FR-018c, FR-018d.
#
# One multi-row INSERT carrying every payment of the request, all sharing one
# batch_id. One statement rather than one per payment: a 1,000-payment request
# holds the payer's row lock for the duration, so the number of round trips
# while holding it is a correctness-adjacent concern, not just a fast path.
#
# Bind parameters are non-negotiable here and the reason is specific: a
# description is caller-controlled free text, including quotes. The statement
# text is built from the row *count* only — never from any value.
#
# On the transaction path.
module PaymentWriter
  COLUMNS = %w[payer_firm_id payee_firm_id amount_cents description batch_id].freeze

  Row = Struct.new(:payee_firm_id, :cents, :description)

  module_function

  def insert(payer_firm_id:, rows:, batch_id:)
    # An empty payments list is refused as a 400 long before this point, so this
    # is a guard rather than a reachable case. It stays because `INSERT ... VALUES`
    # with no tuples is a syntax error, and a syntax error here would be a 500.
    return if rows.empty?

    ActiveRecord::Base.connection.exec_query(
      sql_for(rows.length), 'insert payments', binds_for(payer_firm_id, rows, batch_id)
    )
  end

  # `($1, $2, $3, $4, $5), ($6, ...)` — derived from the count alone.
  def sql_for(row_count)
    tuples = Array.new(row_count) do |index|
      base = index * COLUMNS.length
      placeholders = (1..COLUMNS.length).map { |offset| "$#{base + offset}" }
      "(#{placeholders.join(', ')})"
    end

    "INSERT INTO payments (#{COLUMNS.join(', ')}) VALUES #{tuples.join(', ')}"
  end

  def binds_for(payer_firm_id, rows, batch_id)
    rows.flat_map do |row|
      [
        integer_bind('payer_firm_id', payer_firm_id),
        integer_bind('payee_firm_id', row.payee_firm_id),
        integer_bind('amount_cents', row.cents),
        # Bound as-is. Never trimmed, stripped or normalized: a description is
        # the only record of why money moved (FR-002b).
        text_bind('description', row.description),
        text_bind('batch_id', batch_id)
      ]
    end
  end

  # Strict, for the same reason as BalanceWriter: `Integer()` and `to_i` both
  # truncate a Float silently, and on a money path that is a wrong amount
  # reported as a success.
  def integer_bind(name, value)
    unless value.is_a?(Integer)
      raise ArgumentError, "#{name} must be an Integer, got #{value.class}"
    end

    ActiveRecord::Relation::QueryAttribute.new(name, value, ActiveRecord::Type::BigInteger.new)
  end

  def text_bind(name, value)
    ActiveRecord::Relation::QueryAttribute.new(name, value, ActiveRecord::Type::String.new)
  end
end
