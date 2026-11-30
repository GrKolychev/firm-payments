require 'rails_helper'

# Stage 4 of research.md section 4: the one business rule that needs no stored
# data. FR-012, FR-001a.
#
# A denial is not a Fault. A 422 is bare and carries no body at all (FR-011), so
# what this stage returns is a reason for the log and the counter, never
# anything that reaches a response.
RSpec.describe BusinessRules do
  PAYER = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  OTHER = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  def validated(payer, *payees)
    payments = payees.map { |payee| ContractValidator::Payment.new(1, payee, 'Referral fee') }
    ContractValidator::Validated.new(payer, payments)
  end

  def reason_for(payer, *payees) = described_class.request_only_denial(validated(payer, *payees))

  describe 'a request that names no self-payment' do
    it 'is not denied' do
      expect(reason_for(PAYER, OTHER)).to be_nil
    end

    it 'is not denied when several distinct payees are named' do
      expect(reason_for(PAYER, OTHER, 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25')).to be_nil
    end
  end

  describe 'the payer is also a payee (FR-012)' do
    it 'denies the request' do
      expect(reason_for(PAYER, PAYER)).to eq(:self_payment)
    end

    it 'denies the whole request, including its payments to other firms' do
      # The denial is of the request, not of the offending entry: there is no
      # outcome in which the other payments are applied.
      expect(reason_for(PAYER, OTHER, PAYER)).to eq(:self_payment)
    end

    it 'denies it when the self-payment is the first entry' do
      expect(reason_for(PAYER, PAYER, OTHER)).to eq(:self_payment)
    end
  end

  describe 'letter case does not change the outcome (FR-001a)' do
    it 'denies an upper-cased payee against a lower-cased payer' do
      # The part that is easy to miss: a payer ABC... paying a payee abc... is a
      # self-payment. Without the folding this request would be applied, and a
      # firm would pay itself.
      expect(reason_for(PAYER, PAYER.upcase)).to eq(:self_payment)
    end

    it 'denies a lower-cased payee against an upper-cased payer' do
      expect(reason_for(PAYER.upcase, PAYER)).to eq(:self_payment)
    end

    it 'denies a mixed-case spelling of the payer' do
      mixed = PAYER.chars.each_with_index.map { |c, i| i.even? ? c.upcase : c }.join

      expect(reason_for(PAYER, mixed)).to eq(:self_payment)
    end

    it 'does not deny two identifiers that differ by more than case' do
      expect(reason_for(PAYER, OTHER.upcase)).to be_nil
    end
  end

  describe 'decided without any stored data (research.md section 4)' do
    it 'issues no SQL at all' do
      # Stage 4 precedes the transaction, so no connection is checked out and no
      # row is locked for a request this rule denies.
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end

      reason_for(PAYER, PAYER)
      reason_for(PAYER, OTHER)

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty, "expected no SQL, got #{queries.inspect}"
    end

    it 'decides even with no database connection available at all' do
      allow(ActiveRecord::Base).to receive(:connection)
        .and_raise(ActiveRecord::ConnectionNotEstablished)

      expect(reason_for(PAYER, PAYER)).to eq(:self_payment)
    end
  end
end
