# research.md §5, FR-003, FR-004b, Principle IV.
#
# A strict regex admits the value, then string decomposition converts it. There
# is no Float, no BigDecimal and no rounding in this file, and
# spec/unit/amount_spec.rb asserts their absence against this source rather than
# inferring it from a few exact results.
#
# BigDecimal would be permitted by Principle IV but is not used: decomposing a
# string already proven to be two integers is exact by construction and
# introduces no library whose rounding modes could ever be reached.
module Amount
  # The contract's own pattern (contracts/openapi.yaml, `Payment.amount`).
  # Rejects, before any arithmetic, exactly the shapes US4 scenario 2 names:
  # "-5.00", "1.005", "1,200.75", "" and the leading-zero form "01.00".
  PATTERN = /\A(0|[1-9][0-9]*)(?:\.([0-9]{1,2}))?\z/

  # FR-004b. A business limit on one entry in a bulk request, checked before any
  # balance is read, so a larger amount is 400 and not 422.
  MAX_CENTS = 2_147_483_647

  # `error` is nil, :invalid_amount or :amount_above_limit — the error codes
  # contracts/openapi.yaml names, so the validator maps them straight through.
  Result = Struct.new(:cents, :error)

  module_function

  def parse(value)
    # Anything that is not a string is refused rather than raised on: no caller
    # input may produce a 500 (FR-009b).
    return Result.new(nil, :invalid_amount) unless value.is_a?(String)

    match = PATTERN.match(value)
    return Result.new(nil, :invalid_amount) if match.nil?

    cents = to_cents(match[1], match[2])

    # "0" and "0.00" conform to the pattern but are not positive amounts.
    return Result.new(nil, :invalid_amount) unless cents.positive?

    # Well-formed but too large: a distinct code, because a caller can act on
    # the difference between a malformed amount and one over the limit.
    return Result.new(nil, :amount_above_limit) if cents > MAX_CENTS

    Result.new(cents, nil)
  end

  # Both parts are already proven to be digit strings by PATTERN, so String#to_i
  # here is exact and total. The fraction is padded on the right, never scaled:
  # "5800.5" is 5800 dollars and 50 cents, not 5800 dollars and 5 cents.
  def to_cents(dollars, fraction)
    dollars.to_i * 100 + fraction.to_s.ljust(2, '0').to_i
  end
end
