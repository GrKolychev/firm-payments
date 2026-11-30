require 'rails_helper'

# quickstart.md scenario 1, SC-002. The challenge's own sample request, applied
# exactly, through the real middleware stack, the real controller and real
# PostgreSQL.
#
# The figures are the ones docs/challenge.md states, converted to cents: the
# document asserts $36,748.75, $1,700.75 and $14,050.50 after a $13,251.25
# total against a $50,000.00 balance.
RSpec.describe 'the challenge sample request', type: :request do
  SAMPLE = <<~JSON
    {
      "payer_firm_uuid": "3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41",
      "payments": [
        {
          "amount": "6250",
          "payee_firm_uuid": "e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25",
          "description": "Overflow returns, August 2026"
        },
        {
          "amount": "5800.5",
          "payee_firm_uuid": "e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25",
          "description": "Amended returns, August 2026"
        },
        {
          "amount": "1200.75",
          "payee_firm_uuid": "8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10",
          "description": "Bookkeeping cleanup, 3 clients"
        }
      ]
    }
  JSON

  PINECREST = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  LOPEZ = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  NAIR = 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25'

  let(:connection) { ActiveRecord::Base.connection }

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(body = SAMPLE, headers: {})
    post '/bulk_payments', params: body,
         headers: { 'CONTENT_TYPE' => 'application/json' }.merge(headers)
  end

  def balance(uuid)
    connection.select_value(
      'SELECT balance_cents FROM firms WHERE lower(uuid) = $1', 'balance',
      [ ActiveRecord::Relation::QueryAttribute.new('u', uuid, ActiveRecord::Type::String.new) ]
    )
  end

  def payment_rows = connection.exec_query('SELECT * FROM payments ORDER BY id').to_a

  describe 'the response' do
    it 'is 201' do
      submit

      expect(response).to have_http_status(:created)
    end

    it 'has an empty body, carrying no identifier of stored data (FR-011)' do
      # Not batch_id, not firms.id, not payments.id, not a count of rows
      # written. A 201 is an empty acknowledgement.
      submit

      expect(response.body).to eq('')
    end

    it 'echoes the correlation id the caller sent (FR-019)' do
      submit(headers: { 'X-Request-ID' => '7f3a91c4-2b8e-4d05-9a16-c0e4b7d82f39' })

      expect(response.headers['X-Request-ID']).to eq('7f3a91c4-2b8e-4d05-9a16-c0e4b7d82f39')
    end

    it 'carries a generated correlation id when none was sent' do
      submit

      expect(response.headers['X-Request-ID']).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
    end

    it 'discloses no batch id anywhere in the response' do
      submit

      batch_id = payment_rows.first['batch_id']
      expect(response.body).not_to include(batch_id)
      expect(response.headers.to_h.values.map(&:to_s)).not_to include(batch_id)
    end
  end

  describe 'the balances, to the cent (SC-002)' do
    before { submit }

    it 'leaves Pinecrest at $36,748.75' do
      expect(balance(PINECREST)).to eq(3_674_875)
    end

    it 'leaves Lopez at $1,700.75' do
      expect(balance(LOPEZ)).to eq(170_075)
    end

    it 'leaves Nair at $14,050.50, the sum of its two payments' do
      expect(balance(NAIR)).to eq(1_405_050)
    end

    it 'moved exactly the $13,251.25 total' do
      expect(5_000_000 - balance(PINECREST)).to eq(1_325_125)
    end

    it 'conserved the total held across all three firms' do
      expect(balance(PINECREST) + balance(LOPEZ) + balance(NAIR))
        .to eq(5_000_000 + 50_000 + 200_000)
    end
  end

  describe 'the payment rows' do
    before { submit }

    it 'writes three' do
      expect(payment_rows.length).to eq(3)
    end

    it 'records Pinecrest as the payer on all three' do
      payer_id = connection.select_value("SELECT id FROM firms WHERE uuid = '#{PINECREST}'")

      expect(payment_rows.map { |r| r['payer_firm_id'] }.uniq).to eq([ payer_id ])
    end

    it 'records the amounts in the order the request named them' do
      expect(payment_rows.map { |r| r['amount_cents'] }).to eq([ 625_000, 580_050, 120_075 ])
    end

    it 'records each description exactly as submitted' do
      expect(payment_rows.map { |r| r['description'] }).to eq(
        [ 'Overflow returns, August 2026',
          'Amended returns, August 2026',
          'Bookkeeping cleanup, 3 clients' ]
      )
    end

    it 'records the right payee for each payment' do
      nair_id = connection.select_value("SELECT id FROM firms WHERE uuid = '#{NAIR}'")
      lopez_id = connection.select_value("SELECT id FROM firms WHERE uuid = '#{LOPEZ}'")

      expect(payment_rows.map { |r| r['payee_firm_id'] }).to eq([ nair_id, nair_id, lopez_id ])
    end

    it 'gives all three rows one batch_id (FR-018c)' do
      expect(payment_rows.map { |r| r['batch_id'] }.uniq.length).to eq(1)
    end
  end

  describe 'the controller never touches Rails parameter parsing' do
    it 'reads the body from the env key the gate filled' do
      submit

      # If the controller had reached for `params`, an empty parser registry
      # would have left it with nothing and the request would not be a 201.
      expect(response).to have_http_status(:created)
    end

    it 'never calls params' do
      source = File.read(Rails.root.join('app/controllers/bulk_payments_controller.rb'))
      code = source.lines.reject { |line| line.strip.start_with?('#') }.join

      expect(code).not_to match(/\bparams\b/)
    end
  end
end
