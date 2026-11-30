# Stages 4 and 5 of research.md section 4, split by what they need.
#
# Stage 4 is here in full: the self-payment check, the one business rule that
# needs no stored data. A document whose payee equals its payer conforms to the
# contract completely — every field present, every type and pattern correct —
# and what refuses it is the platform's own rule that a firm has one balance, so
# paying itself cannot express anything. By the operator's line that is a
# business rule, so 422, and the whole request is denied including its payments
# to other firms (FR-012).
#
# Stage 5 — unknown firm, insufficient funds, payee ceiling — is left to
# BulkPaymentService, because each of those needs rows read under the lock.
#
# What this returns is a *reason*, for the log and the counter. A 422 carries no
# body (FR-011), so no reason here ever reaches a response.
module BusinessRules
  module_function

  # FR-001a: identifiers are compared folded. A UUID's canonical textual form
  # permits either hexadecimal case, so two spellings denote one identity, and
  # the column is text rather than a native uuid — which moves the
  # responsibility for honouring that onto us (research.md section 6).
  def request_only_denial(validated)
    payer = fold(validated.payer_firm_uuid)

    return :self_payment if validated.payments.any? { |payment| fold(payment.payee_firm_uuid) == payer }

    nil
  end

  def fold(identifier) = identifier.to_s.downcase
end
