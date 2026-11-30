require 'rails_helper'

# US4 scenarios 10 and 11, FR-004b, FR-013b.
#
# Both limits are contract terms, so both are 400 — and both are decided before
# any balance is read, which is the assertion that matters here. A limit checked
# after a lock would have let a caller force a row lock with a request the
# contract already refuses.
RSpec.describe 'the request limits', type: :request do
  PAYER_L = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_L = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  before { load Rails.root.join('db/seeds.rb').to_s }

  def payment(amount = '1')
    { 'amount' => amount, 'payee_firm_uuid' => PAYEE_L, 'description' => 'Referral fee' }
  end

  def submit(payments)
    post '/bulk_payments',
         params: JSON.generate('payer_firm_uuid' => PAYER_L, 'payments' => payments),
         headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def body = JSON.parse(response.body)

  def sql_during(payments)
    queries = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      queries << payload[:sql]
    end
    submit(payments)
    ActiveSupport::Notifications.unsubscribe(subscriber)
    queries
  end

  describe 'the 1,000-payment limit (FR-013b)' do
    it 'processes exactly 1,000' do
      submit(Array.new(1_000) { payment })

      expect(response).to have_http_status(:created)
    end

    it 'writes all 1,000 rows' do
      submit(Array.new(1_000) { payment })

      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments'))
        .to eq(1_000)
    end

    it 'refuses 1,001 with too_many_payments' do
      submit(Array.new(1_001) { payment })

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('too_many_payments')
      expect(body['field']).to eq('payments')
    end

    it 'reads no balance for 1,001 (US4 scenario 10)' do
      # The limit exists to bound how long one request holds the payer's row
      # lock. A 1,001-entry request must not acquire that lock at all.
      expect(sql_during(Array.new(1_001) { payment })).to be_empty
    end

    it 'refuses a far larger list the same way' do
      submit(Array.new(5_000) { payment })

      expect(body['error']).to eq('too_many_payments')
    end
  end

  describe 'the per-payment amount limit (FR-004b)' do
    it 'accepts the maximum, "21474836.47"' do
      submit([ payment('21474836.47') ])

      # The payer cannot afford it, so this is a business denial - which is the
      # point: the amount itself conformed.
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'refuses one cent more with amount_above_limit' do
      submit([ payment('21474836.48') ])

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('amount_above_limit')
      expect(body['field']).to eq('payments[0].amount')
    end

    it 'reads no balance for an over-limit amount (US4 scenario 11)' do
      expect(sql_during([ payment('21474836.48') ])).to be_empty
    end

    it 'is 400 rather than 422, because the limit is a contract term' do
      submit([ payment('21474836.48') ])

      expect(response).not_to have_http_status(:unprocessable_content)
    end

    it 'names the offending payment when it is not the first' do
      submit([ payment, payment, payment('99999999.99') ])

      expect(body['error']).to eq('amount_above_limit')
      expect(body['field']).to eq('payments[2].amount')
    end
  end

  describe 'the count limit is checked before the amounts' do
    it 'reports too_many_payments for an oversized list of bad amounts' do
      # Otherwise a caller fixing a 1,001-entry request would be told about an
      # amount and would fix the wrong thing.
      submit(Array.new(1_001) { payment('nonsense') })

      expect(body['error']).to eq('too_many_payments')
    end
  end
end
