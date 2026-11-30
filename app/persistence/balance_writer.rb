# research.md section 8 statements 4 and 5, data-model.md `firms.balance_cents`,
# Principle IV.
#
# The arithmetic is done by the database on the stored column — `balance_cents
# - $1` — rather than by reading a balance into Ruby and writing a computed
# total back. Under the lock either would be correct, but only one of them stays
# correct if the lock is ever wrong, and the difference costs nothing.
#
# On the transaction path. Both values are bound; neither is interpolated.
module BalanceWriter
  DEBIT_SQL = 'UPDATE firms SET balance_cents = balance_cents - $1 WHERE id = $2'
  CREDIT_SQL = 'UPDATE firms SET balance_cents = balance_cents + $1 WHERE id = $2'

  module_function

  def debit(firm_id:, cents:)
    write(DEBIT_SQL, 'debit payer', firm_id, cents)
  end

  def credit(firm_id:, cents:)
    write(CREDIT_SQL, 'credit payee', firm_id, cents)
  end

  def write(sql, name, firm_id, cents)
    ActiveRecord::Base.connection.exec_query(
      sql, name, [ integer_bind('cents', cents), integer_bind('id', firm_id) ]
    )
  end

  # A strict type check, not `Integer()` and not `to_i`. Both of those truncate
  # a Float silently — `Integer(12007.5)` is 12007, which would turn $120.075
  # into $120.07 and call it success. A value that is not already a whole number
  # of cents is a bug upstream of here, and Principle IV is only enforceable at
  # this boundary if the boundary refuses rather than rounds.
  def integer_bind(name, value)
    unless value.is_a?(Integer)
      raise ArgumentError, "#{name} must be an Integer number of cents, got #{value.class}"
    end

    ActiveRecord::Relation::QueryAttribute.new(name, value, ActiveRecord::Type::BigInteger.new)
  end
end
