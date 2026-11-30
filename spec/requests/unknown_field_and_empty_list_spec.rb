require 'rails_helper'

# research.md section 4a: the two rules the operator's line **moved** from 422
# to 400, and so the two most likely to be written from the stale spec wording.
#
# `additionalProperties: false` and `minItems: 1` are contract terms, not
# business rules, so a document violating either is not in accordance with the
# contract and never reaches a business rule.
RSpec.describe 'an unknown field and an empty list are 400, not 422', type: :request do
  PAYER_UUID_X = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_UUID_X = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(document)
    post '/bulk_payments', params: JSON.generate(document),
         headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def body = JSON.parse(response.body)

  def payment(overrides = {})
    { 'amount' => '100', 'payee_firm_uuid' => PAYEE_UUID_X, 'description' => 'Referral fee' }
      .merge(overrides)
  end

  def document(overrides = {})
    { 'payer_firm_uuid' => PAYER_UUID_X, 'payments' => [ payment ] }.merge(overrides)
  end

  describe 'a field the contract does not define, at the root (FR-013c, as corrected)' do
    before { submit(document('currency' => 'EUR')) }

    it 'is 400 and not a bare 422' do
      expect(response).to have_http_status(:bad_request)
    end

    it 'names the offending field' do
      expect(body['error']).to eq('unknown_field')
      expect(body['field']).to eq('currency')
    end

    it 'is never accepted with the field ignored' do
      # A caller that sent "currency": "EUR" and received 201 would believe the
      # platform honoured an instruction it never read.
      expect(response).not_to have_http_status(:created)
    end

    it 'leaves nothing written' do
      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end
  end

  describe 'a field the contract does not define, inside a payment' do
    before { submit(document('payments' => [ payment('currency' => 'EUR') ])) }

    it 'is 400' do
      expect(response).to have_http_status(:bad_request)
    end

    it 'names the offending field with its indexed path' do
      expect(body['error']).to eq('unknown_field')
      expect(body['field']).to eq('payments[0].currency')
    end
  end

  describe 'an empty payments list (FR-013, as corrected)' do
    before { submit(document('payments' => [])) }

    it 'is 400 and not a bare 422' do
      expect(response).to have_http_status(:bad_request)
    end

    it 'names the rule' do
      expect(body['error']).to eq('empty_payments')
      expect(body['field']).to eq('payments')
    end

    it 'is never answered 201 for nothing created' do
      # D3's intent survives the reclassification: the request is still
      # refused, as a 400 rather than a 422.
      expect(response).not_to have_http_status(:created)
    end
  end

  describe 'both are decided before the transaction opens (FR-013c)' do
    def sql_for(document)
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end
      submit(document)
      ActiveSupport::Notifications.unsubscribe(subscriber)
      queries
    end

    it 'locks no row for an unknown field' do
      expect(sql_for(document('currency' => 'EUR'))).to be_empty
    end

    it 'locks no row for an empty list' do
      expect(sql_for(document('payments' => []))).to be_empty
    end
  end

  describe 'a misspelled known field is an unknown field, not a missing one' do
    it 'reports unknown_field for a near-miss spelling' do
      # The caller sent something; it just is not a field the contract defines.
      submit({ 'payer_firm_uuids' => PAYER_UUID_X, 'payments' => [ payment ] })

      expect(body['error']).to eq('unknown_field')
      expect(body['field']).to eq('payer_firm_uuids')
    end

    it 'reports unknown_field for a case variant' do
      submit(document('Payments' => [ payment ]))

      expect(body['error']).to eq('unknown_field')
    end
  end
end
