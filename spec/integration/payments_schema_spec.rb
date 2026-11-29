require 'rails_helper'

# data-model.md `payments.*`. Three of the constraints below merely restate an
# invariant receipt-time validation already guarantees, and are kept as the
# table documenting what it may hold; if one of them ever fires in production it
# is evidence that validation was bypassed, not the rule working as intended.
RSpec.describe 'the payments table' do
  def connection
    ActiveRecord::Base.connection
  end

  def insert_firm(name:, uuid:, balance_cents: 0)
    connection.select_value(
      'INSERT INTO firms (name, balance_cents, uuid) VALUES ($1, $2, $3) RETURNING id',
      'insert firm',
      [ name, balance_cents, uuid ]
    )
  end

  def insert_payment(payer_firm_id:, payee_firm_id:, amount_cents: 1, description: 'Referral fee',
                     batch_id: '11111111-1111-4111-8111-111111111111')
    connection.exec_query(
      'INSERT INTO payments (payer_firm_id, payee_firm_id, amount_cents, description, batch_id)
       VALUES ($1, $2, $3, $4, $5)',
      'insert payment',
      [ payer_firm_id, payee_firm_id, amount_cents, description, batch_id ]
    )
  end

  let(:payer) { insert_firm(name: 'Pinecrest CPA Group', uuid: '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41') }
  let(:payee) { insert_firm(name: 'Lopez Bookkeeping',   uuid: '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10') }

  describe 'the amount (data-model.md payments.amount_cents)' do
    it 'is 64-bit, not the 32-bit INTEGER docs/challenge.md writes (FR-004a)' do
      column = connection.columns('payments').find { |c| c.name == 'amount_cents' }

      expect(column.sql_type).to eq('bigint')
    end

    it 'refuses zero' do
      expect {
        insert_payment(payer_firm_id: payer, payee_firm_id: payee, amount_cents: 0)
      }.to raise_error(ActiveRecord::StatementInvalid, /violates check constraint/)
    end

    it 'refuses a negative amount' do
      expect {
        insert_payment(payer_firm_id: payer, payee_firm_id: payee, amount_cents: -1)
      }.to raise_error(ActiveRecord::StatementInvalid, /violates check constraint/)
    end

    it 'accepts a strictly positive amount' do
      expect {
        insert_payment(payer_firm_id: payer, payee_firm_id: payee, amount_cents: 1_200_75)
      }.not_to raise_error
    end
  end

  describe 'the two firm references (data-model.md payments.payer_firm_id, payments.payee_firm_id)' do
    it 'refuses a payer that is not a firm on the platform' do
      expect {
        insert_payment(payer_firm_id: 999_999, payee_firm_id: payee)
      }.to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it 'refuses a payee that is not a firm on the platform' do
      expect {
        insert_payment(payer_firm_id: payer, payee_firm_id: 999_999)
      }.to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it 'refuses a payer that is also the payee (FR-012)' do
      # FR-012 denies such a request long before the transaction opens. The
      # constraint exists so the table cannot hold a row the platform says is
      # impossible.
      expect {
        insert_payment(payer_firm_id: payer, payee_firm_id: payer)
      }.to raise_error(ActiveRecord::StatementInvalid, /violates check constraint/)
    end
  end

  describe 'the batch id (data-model.md payments.batch_id, FR-018c)' do
    it 'is required' do
      expect {
        insert_payment(payer_firm_id: payer, payee_firm_id: payee, batch_id: nil)
      }.to raise_error(ActiveRecord::NotNullViolation)
    end

    it 'is indexed, because reconciliation looks a whole request up by it' do
      indexed = connection.indexes('payments').map(&:columns)

      expect(indexed).to include([ 'batch_id' ])
    end
  end

  describe 'the description (data-model.md payments.description)' do
    it 'is nullable — data-model.md records `description NOT NULL` as deliberately absent' do
      # The contract already requires the field with at least one non-whitespace
      # character, so NOT NULL would restate a guarantee twice over without the
      # column documenting anything the contract does not.
      expect {
        insert_payment(payer_firm_id: payer, payee_firm_id: payee, description: nil)
      }.not_to raise_error
    end

    it 'stores the text exactly as submitted, never trimmed or normalized (FR-002b)' do
      submitted = "  Bookkeeping cleanup,\tthree clients \n"
      insert_payment(payer_firm_id: payer, payee_firm_id: payee, description: submitted)

      expect(connection.select_value('SELECT description FROM payments')).to eq(submitted)
    end
  end
end
