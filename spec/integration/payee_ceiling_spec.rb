require 'rails_helper'

# US4 scenario 12, FR-013a, quickstart.md scenario 12, data-model.md
# `firms.balance_cents`.
#
# The point of this file is the *absence* of a database error. A credit that
# would overflow the column is a foreseeable condition, and a foreseeable
# condition must not reach the caller as an unknown outcome. So it is decided in
# Ruby against the value read under the lock, before the UPDATE is issued, and
# the ceiling is never actually reached.
RSpec.describe 'a payee at the storage ceiling', type: :request do
  MAX_CENTS = 9_223_372_036_854_775_807

  PAYER_C = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_C = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  OTHER_C = 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25'

  let(:connection) { ActiveRecord::Base.connection }
  let(:sink) { StringIO.new }

  around do |example|
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(sink)
    Counters.reset!
    example.run
  ensure
    Rails.logger = original
  end

  before do
    load Rails.root.join('db/seeds.rb').to_s
    set_balance(PAYEE_C, MAX_CENTS - 1)
  end

  def set_balance(uuid, cents)
    connection.exec_query(
      'UPDATE firms SET balance_cents = $1 WHERE uuid = $2', 'set balance',
      [ ActiveRecord::Relation::QueryAttribute.new('b', cents, ActiveRecord::Type::BigInteger.new),
        ActiveRecord::Relation::QueryAttribute.new('u', uuid, ActiveRecord::Type::String.new) ]
    )
  end

  def balance(uuid)
    connection.select_value("SELECT balance_cents FROM firms WHERE uuid = '#{uuid}'")
  end

  def submit(payments)
    post '/bulk_payments',
         params: JSON.generate('payer_firm_uuid' => PAYER_C, 'payments' => payments),
         headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def payment(payee, amount)
    { 'amount' => amount, 'payee_firm_uuid' => payee, 'description' => 'Referral fee' }
  end

  def structured_lines
    sink.string.each_line.filter_map { |l| JSON.parse(l) rescue nil }
      .select { |h| h.is_a?(Hash) && h.key?('outcome') }
  end

  describe 'crediting two cents to a payee one cent below the maximum' do
    before { submit([ payment(PAYEE_C, '0.02') ]) }

    it 'answers 422' do
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'answers with an empty body, like every other denial' do
      expect(response.body).to eq('')
    end

    it 'raises no database error — the outcome is decided, not unknown' do
      expect(response.status).not_to eq(500)
      expect(response.status).not_to eq(503)
    end

    it 'leaves the payee exactly where it was' do
      expect(balance(PAYEE_C)).to eq(MAX_CENTS - 1)
    end

    it 'leaves the payer undebited' do
      expect(balance(PAYER_C)).to eq(5_000_000)
    end

    it 'writes no payment row' do
      expect(connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end

    it 'logs the reason as a storage-ceiling denial' do
      expect(structured_lines.first['reason']).to eq('payee_ceiling')
    end

    it 'advances that reason\'s counter' do
      expect(Counters.snapshot[:payee_ceiling]).to eq(1)
    end

    it 'does not disclose the reason in the response' do
      expect(response.body).not_to include('ceiling')
      expect(response.headers.to_h.values.map(&:to_s).join).not_to include('ceiling')
    end
  end

  describe 'the boundary' do
    it 'accepts a credit that lands exactly on the maximum' do
      # The ceiling is "would take it above", so landing on it is allowed.
      submit([ payment(PAYEE_C, '0.01') ])

      expect(response).to have_http_status(:created)
      expect(balance(PAYEE_C)).to eq(MAX_CENTS)
    end

    it 'refuses a credit one cent past the maximum' do
      submit([ payment(PAYEE_C, '0.02') ])

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe 'the summed credit is what is measured (FR-016b)' do
    it 'refuses when two payments to one payee together pass the ceiling' do
      # Each is one cent and each alone would fit. The check must run against
      # the credit map, not against individual payments.
      set_balance(PAYEE_C, MAX_CENTS - 1)

      submit([ payment(PAYEE_C, '0.01'), payment(PAYEE_C, '0.01') ])

      expect(response).to have_http_status(:unprocessable_content)
      expect(balance(PAYEE_C)).to eq(MAX_CENTS - 1)
    end
  end

  describe 'the whole request is denied, not just the offending payment' do
    it 'leaves a second, unrelated payee uncredited' do
      submit([ payment(PAYEE_C, '0.02'), payment(OTHER_C, '100') ])

      expect(response).to have_http_status(:unprocessable_content)
      expect(balance(OTHER_C)).to eq(200_000)
      expect(connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end
  end

  describe 'the CHECK constraint is never what refuses it' do
    it 'issues no UPDATE at all for a ceiling denial' do
      # If the check had been left to the database, the request would fail as a
      # StatementInvalid on the money path rather than as a decided 422.
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        statements << payload[:sql]
      end

      submit([ payment(PAYEE_C, '0.02') ])

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(statements.grep(/UPDATE firms/)).to be_empty
    end
  end
end
