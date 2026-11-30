# Stage 3 of research.md section 4: conformance of a parsed document against
# contracts/openapi.yaml. Every refusal is a 400, and exactly one is reported —
# FR-009a asks for "the path of the field that failed" in the singular.
#
# Nothing here reads stored data or checks out a connection. That is what lets
# FR-013c's unknown-field check be decided before the transaction opens, and
# what keeps the hostile-input corpus of FR-009c away from the database
# entirely.
#
# **What "the first fault in document order" means here**, since a parsed Hash
# only partly preserves it: the top-level keys are scanned in the order they
# appear, then the required top-level fields, then the rules about the list as a
# whole, then each payment in index order, and within a payment its own keys in
# the order they appear followed by its field rules in the contract's order.
# A whole-list rule therefore precedes any individual payment's fault, which is
# deliberate: otherwise a 1,001-entry list of bad amounts would be answered
# invalid_amount and a caller would fix the wrong thing.
module ContractValidator
  TOP_LEVEL_FIELDS = %w[payer_firm_uuid payments].freeze
  PAYMENT_FIELDS = %w[amount payee_firm_uuid description].freeze

  # contracts/openapi.yaml, `payments.maxItems` / `minItems`. Both are contract
  # terms, so violating either is 400 and not 422 (research.md section 4).
  MAX_PAYMENTS = 1_000

  # data-model.md: at most 500 Unicode **code points**, so a description in a
  # non-Latin script is not silently shorter than one in ASCII, and an astral
  # character sent as a surrogate escape pair counts as one.
  MAX_DESCRIPTION_LENGTH = 500

  # The only two forbidden characters. Everything else is permitted, tabs and
  # newlines included.
  FORBIDDEN_IN_DESCRIPTION = /[\u0000�]/

  # Unicode-aware on purpose: "at least one non-whitespace character" should not
  # depend on whether the whitespace happens to be ASCII.
  NON_WHITESPACE = /[^[:space:]]/

  Payment = Struct.new(:cents, :payee_firm_uuid, :description)
  Validated = Struct.new(:payer_firm_uuid, :payments)
  Result = Struct.new(:validated, :fault) do
    def ok? = fault.nil?
  end

  module_function

  def validate(document)
    fault = first_fault(document)
    return Result.new(nil, fault) if fault

    Result.new(build(document), nil)
  end

  def first_fault(document)
    unknown_field_fault(document, TOP_LEVEL_FIELDS, '') ||
      missing_field_fault(document, TOP_LEVEL_FIELDS, '') ||
      payer_fault(document) ||
      payments_list_fault(document) ||
      first_payment_fault(document['payments'])
  end

  # --- top level ----------------------------------------------------------

  def payer_fault(document)
    return nil if document['payer_firm_uuid'].is_a?(String)

    # No format rule is applied: the specification states none, and inventing
    # one would add a validation rule nobody asked for (research.md section 6).
    wrong_type('payer_firm_uuid')
  end

  def payments_list_fault(document)
    payments = document['payments']

    return wrong_type('payments') unless payments.is_a?(Array)

    if payments.empty?
      return fault(:empty_payments, 'payments', 'must contain at least one payment')
    end

    if payments.length > MAX_PAYMENTS
      return fault(:too_many_payments, 'payments',
                   "must contain at most #{MAX_PAYMENTS} payments")
    end

    nil
  end

  # --- one payment --------------------------------------------------------

  def first_payment_fault(payments)
    payments.each_with_index do |payment, index|
      fault = payment_fault(payment, "payments[#{index}]")
      return fault if fault
    end

    nil
  end

  def payment_fault(payment, path)
    return wrong_type(path) unless payment.is_a?(Hash)

    unknown_field_fault(payment, PAYMENT_FIELDS, "#{path}.") ||
      missing_field_fault(payment, PAYMENT_FIELDS, "#{path}.") ||
      amount_fault(payment['amount'], "#{path}.amount") ||
      payee_fault(payment['payee_firm_uuid'], "#{path}.payee_firm_uuid") ||
      description_fault(payment['description'], "#{path}.description")
  end

  def amount_fault(value, path)
    error = Amount.parse(value).error
    return nil if error.nil?

    # Amount already distinguishes a malformed amount from a well-formed one
    # over the limit, and both codes are ones contracts/openapi.yaml names.
    fault(error, path, amount_rule(error))
  end

  def amount_rule(error)
    if error == :amount_above_limit
      "must not exceed #{Amount::MAX_CENTS} cents"
    else
      'must be a string holding a positive US dollar value with at most two decimal places'
    end
  end

  def payee_fault(value, path)
    value.is_a?(String) ? nil : wrong_type(path)
  end

  def description_fault(value, path)
    return wrong_type(path) unless value.is_a?(String)

    if value.length > MAX_DESCRIPTION_LENGTH
      # String#length counts code points, which is the rule exactly.
      return fault(:description_too_long, path,
                   "must be at most #{MAX_DESCRIPTION_LENGTH} Unicode characters")
    end

    unless NON_WHITESPACE.match?(value)
      return fault(:description_blank, path, 'must hold at least one non-whitespace character')
    end

    if FORBIDDEN_IN_DESCRIPTION.match?(value)
      # Never accepted with the character removed: a description is the only
      # record of why money moved, so silently altering it is not an option.
      return fault(:description_forbidden_character, path,
                   'must not contain NUL or the Unicode replacement character')
    end

    nil
  end

  # --- shared -------------------------------------------------------------

  # Scans the object's own keys in the order they appear, so the fault reported
  # is the first undefined field a reader of the document would reach.
  def unknown_field_fault(object, defined_fields, prefix)
    unknown = object.keys.find { |key| !defined_fields.include?(key) }
    return nil if unknown.nil?

    fault(:unknown_field, "#{prefix}#{unknown}", 'is not a field defined by this contract')
  end

  def missing_field_fault(object, required_fields, prefix)
    absent = required_fields.find { |field| !object.key?(field) }
    return nil if absent.nil?

    fault(:missing_field, "#{prefix}#{absent}", 'is required')
  end

  def wrong_type(path)
    fault(:wrong_type, path, 'is not of the type this contract defines')
  end

  def fault(error, field, rule)
    Fault.new(error: error, field: field, rule: rule)
  end

  # Only reached once the document is known to conform, so every lookup below
  # is safe and every amount parses.
  def build(document)
    payments = document['payments'].map do |payment|
      Payment.new(
        Amount.parse(payment['amount']).cents,
        payment['payee_firm_uuid'],
        payment['description']
      )
    end

    Validated.new(document['payer_firm_uuid'], payments)
  end
end
