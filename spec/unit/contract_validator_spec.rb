require 'rails_helper'

# Stage 3 of research.md section 4: conformance of a parsed document against
# contracts/openapi.yaml. Every refusal here is a 400 with the error code the
# contract names, and only ever one fault - FR-009a asks for "the path of the
# field that failed" in the singular.
#
# Covers data-model.md `payments.description` and `payments.amount_cents`.
#
# Nothing in this stage reads stored data, so every example below is decided
# without a connection.
RSpec.describe ContractValidator do
  def validate(document) = described_class.validate(document)

  def fault_for(document)
    result = validate(document)
    expect(result.ok?).to be(false), "expected a fault, got #{result.validated.inspect}"
    result.fault
  end

  def payment(overrides = {})
    {
      'amount' => '1200.75',
      'payee_firm_uuid' => '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10',
      'description' => 'Bookkeeping cleanup, 3 clients'
    }.merge(overrides)
  end

  def document(overrides = {})
    {
      'payer_firm_uuid' => '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41',
      'payments' => [ payment ]
    }.merge(overrides)
  end

  describe 'a conforming document' do
    it 'is accepted' do
      expect(validate(document).ok?).to be(true)
    end

    it 'converts each amount to integer cents once, here rather than twice later' do
      validated = validate(document).validated

      expect(validated.payments.first[:cents]).to eq(120_075)
    end

    it 'carries the payer identifier through unchanged' do
      validated = validate(document).validated

      expect(validated.payer_firm_uuid).to eq('3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41')
    end

    it 'carries the description through byte-for-byte, spaces included (FR-002b)' do
      submitted = '  spaced out  '
      validated = validate(document('payments' => [ payment('description' => submitted) ])).validated

      expect(validated.payments.first[:description]).to eq(submitted)
    end

    it 'accepts exactly 1,000 payments' do
      expect(validate(document('payments' => Array.new(1_000) { payment })).ok?).to be(true)
    end
  end

  describe 'a missing field' do
    it 'reports the absent payer identifier' do
      fault = fault_for({ 'payments' => [ payment ] })

      expect(fault.error).to eq('missing_field')
      expect(fault.field).to eq('payer_firm_uuid')
    end

    it 'reports the absent payments list' do
      fault = fault_for({ 'payer_firm_uuid' => 'a' })

      expect(fault.error).to eq('missing_field')
      expect(fault.field).to eq('payments')
    end

    it 'reports an absent field inside a payment with its indexed path' do
      fault = fault_for(document('payments' => [ payment.except('description') ]))

      expect(fault.error).to eq('missing_field')
      expect(fault.field).to eq('payments[0].description')
    end

    it 'indexes the payment that actually failed, not the first' do
      fault = fault_for(document('payments' => [ payment, payment, payment.except('amount') ]))

      expect(fault.field).to eq('payments[2].amount')
    end
  end

  describe 'a wrong type' do
    it 'rejects a payer identifier that is not a string' do
      fault = fault_for(document('payer_firm_uuid' => 42))

      expect(fault.error).to eq('wrong_type')
      expect(fault.field).to eq('payer_firm_uuid')
    end

    it 'rejects a payments value that is not an array' do
      fault = fault_for(document('payments' => {}))

      expect(fault.error).to eq('wrong_type')
      expect(fault.field).to eq('payments')
    end

    it 'rejects a payment that is not an object' do
      fault = fault_for(document('payments' => [ 'not an object' ]))

      expect(fault.error).to eq('wrong_type')
      expect(fault.field).to eq('payments[0]')
    end

    it 'rejects a payee identifier that is not a string' do
      fault = fault_for(document('payments' => [ payment('payee_firm_uuid' => 7) ]))

      expect(fault.error).to eq('wrong_type')
      expect(fault.field).to eq('payments[0].payee_firm_uuid')
    end

    it 'rejects a description that is not a string' do
      fault = fault_for(document('payments' => [ payment('description' => [ 'a' ]) ]))

      expect(fault.error).to eq('wrong_type')
      expect(fault.field).to eq('payments[0].description')
    end

    it 'rejects an amount sent as a JSON number' do
      # contracts/openapi.yaml: "A JSON number is rejected 400." The code is
      # invalid_amount, whose published rule is "must be a string holding a
      # positive US dollar value with at most two decimal places" - that rule
      # already covers a non-string, so a second code would say less.
      fault = fault_for(document('payments' => [ payment('amount' => 1200.75) ]))

      expect(fault.error).to eq('invalid_amount')
      expect(fault.field).to eq('payments[0].amount')
    end
  end

  describe 'an unknown field (FR-013c, as corrected to 400)' do
    it 'rejects one at the top level' do
      # Never accepted with the field ignored: a caller that sent
      # "currency": "EUR" and received 201 would believe the platform honoured
      # an instruction it never read.
      fault = fault_for(document('currency' => 'EUR'))

      expect(fault.error).to eq('unknown_field')
      expect(fault.field).to eq('currency')
    end

    it 'rejects one inside a payment, with its indexed path' do
      fault = fault_for(document('payments' => [ payment('currency' => 'EUR') ]))

      expect(fault.error).to eq('unknown_field')
      expect(fault.field).to eq('payments[0].currency')
    end

    it 'rejects a field differing from a known one only in case' do
      fault = fault_for(document('Payer_Firm_UUID' => 'a'))

      expect(fault.error).to eq('unknown_field')
    end
  end

  describe 'the payments list' do
    it 'rejects an empty list (FR-013, as corrected to 400)' do
      fault = fault_for(document('payments' => []))

      expect(fault.error).to eq('empty_payments')
      expect(fault.field).to eq('payments')
    end

    it 'rejects 1,001 payments' do
      fault = fault_for(document('payments' => Array.new(1_001) { payment }))

      expect(fault.error).to eq('too_many_payments')
      expect(fault.field).to eq('payments')
    end

    it 'rejects the count before inspecting any individual payment' do
      # Otherwise a 1,001-entry list of bad amounts would be answered
      # invalid_amount, and a caller would fix the wrong thing.
      oversized = Array.new(1_001) { payment('amount' => 'nonsense') }
      fault = fault_for(document('payments' => oversized))

      expect(fault.error).to eq('too_many_payments')
    end
  end

  describe 'the amount' do
    it 'rejects a shape the contract does not define' do
      fault = fault_for(document('payments' => [ payment('amount' => '1.005') ]))

      expect(fault.error).to eq('invalid_amount')
      expect(fault.field).to eq('payments[0].amount')
    end

    it 'rejects zero' do
      expect(fault_for(document('payments' => [ payment('amount' => '0') ])).error)
        .to eq('invalid_amount')
    end

    it 'accepts the per-payment maximum' do
      expect(validate(document('payments' => [ payment('amount' => '21474836.47') ])).ok?).to be(true)
    end

    it 'rejects one cent above the per-payment limit with its own code (FR-004b)' do
      fault = fault_for(document('payments' => [ payment('amount' => '21474836.48') ]))

      expect(fault.error).to eq('amount_above_limit')
      expect(fault.field).to eq('payments[0].amount')
    end
  end

  describe 'the description (data-model.md payments.description)' do
    it 'accepts exactly 500 characters' do
      expect(validate(document('payments' => [ payment('description' => 'a' * 500) ])).ok?).to be(true)
    end

    it 'rejects 501 characters' do
      fault = fault_for(document('payments' => [ payment('description' => 'a' * 501) ]))

      expect(fault.error).to eq('description_too_long')
      expect(fault.field).to eq('payments[0].description')
    end

    it 'counts Unicode code points, not bytes' do
      # 500 three-byte characters is 1,500 bytes and must be accepted, so a
      # description in a non-Latin script is not silently shorter than one in
      # ASCII.
      description = [ 0x4E2D ].pack('U') * 500

      expect(description.bytesize).to eq(1_500)

      expect(validate(document('payments' => [ payment('description' => description) ])).ok?).to be(true)
    end

    it 'counts a character outside the Basic Multilingual Plane as one' do
      # 500 astral characters: 500 code points, 2,000 bytes. Counting UTF-16
      # units would reject it and counting bytes would reject it four times over.
      description = [ 0x1F600 ].pack('U') * 500

      expect(validate(document('payments' => [ payment('description' => description) ])).ok?).to be(true)
    end

    it 'rejects 501 astral characters, proving the limit is not counting units' do
      description = [ 0x1F600 ].pack('U') * 501

      expect(fault_for(document('payments' => [ payment('description' => description) ])).error)
        .to eq('description_too_long')
    end

    it 'rejects an empty description' do
      fault = fault_for(document('payments' => [ payment('description' => '') ]))

      expect(fault.error).to eq('description_blank')
      expect(fault.field).to eq('payments[0].description')
    end

    it 'rejects a description of only spaces' do
      expect(fault_for(document('payments' => [ payment('description' => '   ') ])).error)
        .to eq('description_blank')
    end

    it 'rejects a description of only newlines and tabs' do
      # Newlines and tabs are legitimate *content*, but a description made only
      # of them holds no non-whitespace character (quickstart.md scenario 6).
      expect(fault_for(document('payments' => [ payment('description' => "\n\t\n") ])).error)
        .to eq('description_blank')
    end

    it 'accepts a multi-line description that has content' do
      multi_line = "Q3 reconciliation\nInvoices 118-124\nAgreed per call 14 Aug"

      expect(validate(document('payments' => [ payment('description' => multi_line) ])).ok?).to be(true)
    end

    it 'rejects NUL' do
      # PostgreSQL text cannot hold U+0000, so admitting one would turn caller
      # input into a database error on the money path - which is how a 500 would
      # escape FR-009b.
      fault = fault_for(document('payments' => [ payment('description' => "a\u0000b") ]))

      expect(fault.error).to eq('description_forbidden_character')
      expect(fault.field).to eq('payments[0].description')
    end

    it 'rejects U+FFFD' do
      # So its presence in stored data always indicates a lossy decode rather
      # than possibly being content a caller typed.
      expect(fault_for(document('payments' => [ payment('description' => "a�b") ])).error)
        .to eq('description_forbidden_character')
    end

    it 'never accepts a forbidden character with the character removed' do
      submitted = "a\u0000b"
      result = validate(document('payments' => [ payment('description' => submitted) ]))

      expect(result.ok?).to be(false)
    end
  end

  describe 'only one fault is ever reported (FR-009a)' do
    it 'reports a single fault even when several rules are broken' do
      broken = document(
        'currency' => 'EUR',
        'payments' => [ payment('amount' => 'nonsense', 'description' => '') ]
      )

      expect(validate(broken).fault).to be_a(Fault)
    end

    it 'reports the top-level unknown field before a later payment fault' do
      broken = document('currency' => 'EUR', 'payments' => [ payment('amount' => 'nonsense') ])

      expect(validate(broken).fault.error).to eq('unknown_field')
    end

    it 'reports the earlier payment of two broken ones' do
      broken = document('payments' => [ payment('amount' => 'nonsense'), payment('description' => '') ])

      expect(validate(broken).fault.field).to eq('payments[0].amount')
    end
  end
end
