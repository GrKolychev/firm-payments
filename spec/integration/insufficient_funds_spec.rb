require 'rails_helper'

# US2 scenarios 1-3, SC-004, FR-005, FR-006, quickstart.md scenario 3.
#
# The claim is not only "a 422 comes back" but that the database is left
# indistinguishable from its prior state, so the assertions below compare a full
# snapshot rather than the two balances a reader would think to check.
RSpec.describe 'a payer without the funds', type: :request do
  PAYER = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  LOPEZ_U = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  NAIR_U = 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25'

  let(:connection) { ActiveRecord::Base.connection }

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(payments, payer: PAYER)
    body = { 'payer_firm_uuid' => payer, 'payments' => payments }
    post '/bulk_payments', params: JSON.generate(body),
         headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def payment(payee, amount, description = 'Referral fee')
    { 'amount' => amount, 'payee_firm_uuid' => payee, 'description' => description }
  end

  # Everything that could record that something happened.
  def snapshot
    {
      firms: connection.exec_query('SELECT id, name, balance_cents, uuid FROM firms ORDER BY id').to_a,
      payments: connection.exec_query('SELECT * FROM payments ORDER BY id').to_a,
      payment_count: connection.select_value('SELECT count(*) FROM payments'),
      total_held: connection.select_value('SELECT SUM(balance_cents) FROM firms')
    }
  end

  describe 'one cent short (US2 scenario 1)' do
    it 'answers 422' do
      submit([ payment(LOPEZ_U, '50000.01') ])

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'answers with an empty body' do
      submit([ payment(LOPEZ_U, '50000.01') ])

      expect(response.body).to eq('')
    end

    it 'still carries the correlation id (FR-019)' do
      submit([ payment(LOPEZ_U, '50000.01') ])

      expect(response.headers['X-Request-ID']).to be_present
    end

    it 'leaves the database byte-identical' do
      before_state = snapshot

      submit([ payment(LOPEZ_U, '50000.01') ])

      expect(snapshot).to eq(before_state)
    end

    it 'applies the same request when the payer has exactly enough' do
      # The boundary from the other side, so the example above is known to be
      # about the missing cent and not about the shape of the request.
      submit([ payment(LOPEZ_U, '50000') ])

      expect(response).to have_http_status(:created)
    end
  end

  describe 'affordable individually, unaffordable together (US2 scenario 2)' do
    # Pinecrest holds $50,000. Either payment alone is affordable; the two are
    # not.
    let(:payments) { [ payment(LOPEZ_U, '30000'), payment(NAIR_U, '30000') ] }

    it 'answers 422' do
      submit(payments)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'does not apply even the affordable first payment (SC-004)' do
      submit(payments)

      expect(connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end

    it 'leaves the first payee uncredited' do
      submit(payments)

      expect(connection.select_value(
        "SELECT balance_cents FROM firms WHERE uuid = '#{LOPEZ_U}'"
      )).to eq(50_000)
    end

    it 'leaves the payer undebited' do
      submit(payments)

      expect(connection.select_value(
        "SELECT balance_cents FROM firms WHERE uuid = '#{PAYER}'"
      )).to eq(5_000_000)
    end

    it 'leaves the database byte-identical' do
      before_state = snapshot

      submit(payments)

      expect(snapshot).to eq(before_state)
    end
  end

  describe 'the comparison is against the total (US2 scenario 3)' do
    it 'denies a long list whose total just exceeds the balance' do
      # 101 payments of $495.05 is $50,000.05, five cents over.
      payments = Array.new(101) { payment(LOPEZ_U, '495.05') }

      submit(payments)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'applies a long list whose total just fits' do
      # 100 payments of $500.00 is exactly $50,000.00.
      payments = Array.new(100) { payment(LOPEZ_U, '500') }

      submit(payments)

      expect(response).to have_http_status(:created)
      expect(connection.select_value("SELECT balance_cents FROM firms WHERE uuid = '#{PAYER}'"))
        .to eq(0)
    end

    it 'leaves nothing behind for the denied long list' do
      before_state = snapshot

      submit(Array.new(101) { payment(LOPEZ_U, '495.05') })

      expect(snapshot).to eq(before_state)
    end
  end

  describe 'the balance is read under the lock (FR-016a)' do
    it 'reads the payer balance from the locked set, not by an earlier read' do
      # Asserted structurally: the lock is the first statement of the
      # transaction, so any balance the decision used came from it. A SELECT of
      # a balance before the lock would appear here.
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        statements << payload[:sql] unless payload[:name] == 'TRANSACTION'
      end

      submit([ payment(LOPEZ_U, '50000.01') ])

      ActiveSupport::Notifications.unsubscribe(subscriber)

      balance_reads = statements.select { |sql| sql.match?(/balance_cents/i) }
      expect(balance_reads).to eq([ FirmLocker::SQL ])
    end
  end
end
