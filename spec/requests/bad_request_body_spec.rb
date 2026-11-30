require 'rails_helper'

# FR-009a, SC-011, quickstart.md scenario 8, contracts/openapi.yaml `BadRequest`.
#
# A 400 is the one refusal that names the problem, and it may do so because what
# the contract defines is public: naming a mismatch against it discloses nothing
# about stored data. That is exactly the test FR-009a sets.
#
# The submitted value is never echoed back, which this file asserts for each
# case with a distinctive value planted in the request.
RSpec.describe 'the 400 body', type: :request do
  PAYER_ID = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_ID = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  # contracts/openapi.yaml, BadRequest.error - the twelve codes it enumerates.
  ENUMERATED_CODES = %w[
    invalid_amount missing_field wrong_type amount_above_limit
    description_too_long description_blank description_forbidden_character
    unknown_field empty_payments too_many_payments duplicate_key malformed_body
  ].freeze

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(raw)
    post '/bulk_payments', params: raw, headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def body = JSON.parse(response.body)

  def payment(overrides = {})
    { 'amount' => '100', 'payee_firm_uuid' => PAYEE_ID, 'description' => 'Referral fee' }
      .merge(overrides)
  end

  def document(overrides = {})
    { 'payer_firm_uuid' => PAYER_ID, 'payments' => [ payment ] }.merge(overrides)
  end

  def json(overrides = {}) = JSON.generate(document(overrides))

  # Each case: a raw body, the code it must produce, and the field path.
  CASES = {
    'a malformed body' => [ 'not json at all', 'malformed_body', '' ],
    'invalid UTF-8' => [ "{\"a\":\"\x80\"}".b, 'malformed_body', '' ],
    'trailing data' => [ '{} extra', 'malformed_body', '' ],
    'a non-object root' => [ '[]', 'malformed_body', '' ],
    'excessive nesting' => [ '{"a":{"b":{"c":{"d":{"e":1}}}}}', 'malformed_body', '' ],
    'a duplicate key' => [ '{"payer_firm_uuid":"a","payer_firm_uuid":"b"}', 'duplicate_key', 'payer_firm_uuid' ]
  }.freeze

  describe 'stage 2 faults, from the bytes' do
    CASES.each do |label, (raw, code, field)|
      context "given #{label}" do
        before { submit(raw) }

        it 'answers 400' do
          expect(response).to have_http_status(:bad_request)
        end

        it "names the error as #{code}" do
          expect(body['error']).to eq(code)
        end

        it 'names the field path' do
          expect(body['field']).to eq(field)
        end

        it 'states the rule in prose' do
          expect(body['rule']).to be_a(String)
          expect(body['rule']).not_to be_empty
        end
      end
    end
  end

  describe 'stage 3 faults, from the parsed document' do
    {
      'missing_field' => [ { 'payer_firm_uuid' => nil }, 'payer_firm_uuid' ],
      'wrong_type' => [ { 'payer_firm_uuid' => 42 }, 'payer_firm_uuid' ],
      'unknown_field' => [ { 'currency' => 'EUR' }, 'currency' ],
      'empty_payments' => [ { 'payments' => [] }, 'payments' ]
    }.each do |code, (overrides, field)|
      it "answers 400 with #{code} naming #{field}" do
        raw = if code == 'missing_field'
                JSON.generate({ 'payments' => [ payment ] })
              else
                json(overrides)
              end
        submit(raw)

        expect(response).to have_http_status(:bad_request)
        expect(body['error']).to eq(code)
        expect(body['field']).to eq(field)
      end
    end

    it 'answers invalid_amount with an indexed path' do
      submit(json('payments' => [ payment, payment('amount' => '1.005') ]))

      expect(body['error']).to eq('invalid_amount')
      expect(body['field']).to eq('payments[1].amount')
    end

    it 'answers amount_above_limit with an indexed path' do
      submit(json('payments' => [ payment('amount' => '21474836.48') ]))

      expect(body['error']).to eq('amount_above_limit')
      expect(body['field']).to eq('payments[0].amount')
    end

    it 'answers too_many_payments' do
      submit(json('payments' => Array.new(1_001) { payment }))

      expect(body['error']).to eq('too_many_payments')
      expect(body['field']).to eq('payments')
    end

    it 'answers description_too_long with an indexed path' do
      submit(json('payments' => [ payment('description' => 'a' * 501) ]))

      expect(body['error']).to eq('description_too_long')
      expect(body['field']).to eq('payments[0].description')
    end

    it 'answers description_blank' do
      submit(json('payments' => [ payment('description' => '   ') ]))

      expect(body['error']).to eq('description_blank')
    end

    it 'answers description_forbidden_character' do
      submit(json('payments' => [ payment('description' => "a\u0000b") ]))

      expect(body['error']).to eq('description_forbidden_character')
    end

    it 'names an unknown field inside a payment with an indexed path' do
      submit(json('payments' => [ payment('currency' => 'EUR') ]))

      expect(body['error']).to eq('unknown_field')
      expect(body['field']).to eq('payments[0].currency')
    end

    it 'uses the dotted-and-indexed form the contract shows' do
      submit(json('payments' => Array.new(3) { payment } + [ payment('amount' => 'nope') ]))

      expect(body['field']).to eq('payments[3].amount')
    end
  end

  describe 'the body shape' do
    before { submit(json('currency' => 'EUR')) }

    it 'carries exactly the three fields BadRequest defines' do
      expect(body.keys.sort).to eq(%w[error field rule])
    end

    it 'is JSON' do
      expect(response.media_type).to eq('application/json')
    end

    it 'uses a code from the twelve the contract enumerates' do
      expect(ENUMERATED_CODES).to include(body['error'])
    end
  end

  describe 'the submitted value is never echoed back' do
    it 'does not echo a bad amount' do
      submit(json('payments' => [ payment('amount' => '99.999') ]))

      expect(response.body).not_to include('99.999')
    end

    it 'does not echo an over-long description' do
      planted = 'SENSITIVE-' + ('x' * 495)
      submit(json('payments' => [ payment('description' => planted) ]))

      expect(response.body).not_to include('SENSITIVE')
    end

    it 'does not echo the value of an unknown field, only its name' do
      submit(json('currency' => 'SENSITIVE-VALUE'))

      expect(body['field']).to eq('currency')
      expect(response.body).not_to include('SENSITIVE-VALUE')
    end

    it 'does not echo a wrongly-typed value' do
      submit(json('payer_firm_uuid' => 'SENSITIVE-NOT-A-STRING'.bytes))

      expect(response.body).not_to include('SENSITIVE')
    end

    it 'does not echo the body of a malformed document' do
      submit('{"SENSITIVE-KEY": ')

      expect(response.body).not_to include('SENSITIVE-KEY')
    end
  end

  describe 'a 400 reaches no stored data (research.md section 4)' do
    it 'issues no SQL for a stage 2 fault' do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end

      submit('not json at all')

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty
    end

    it 'issues no SQL for a stage 3 fault' do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end

      submit(json('currency' => 'EUR'))

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty
    end
  end
end
