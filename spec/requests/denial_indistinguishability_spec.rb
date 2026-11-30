require 'rails_helper'

# FR-011, SC-008, US4 scenarios 8 and 28, quickstart.md scenario 7.
#
# There is no authentication on this endpoint, so any reason in a response would
# be readable by an unauthenticated caller and would become a probe channel for
# which firms exist and what they hold. Every denial is therefore byte-for-byte
# identical, and the reason lives only in the log.
#
# This file asserts that by producing all five business-rule denials and
# comparing the responses, rather than by inspecting the controller.
RSpec.describe 'every denial is indistinguishable', type: :request do
  MAX_C = 9_223_372_036_854_775_807

  PAYER_I = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_I = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  OTHER_I = 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25'
  NOBODY_I = 'ffffffff-ffff-4fff-8fff-ffffffffffff'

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

  before { load Rails.root.join('db/seeds.rb').to_s }

  def payment(payee, amount = '100')
    { 'amount' => amount, 'payee_firm_uuid' => payee, 'description' => 'Referral fee' }
  end

  def submit(payer:, payments:, correlation_id: nil)
    headers = { 'CONTENT_TYPE' => 'application/json' }
    headers['X-Request-ID'] = correlation_id if correlation_id
    post '/bulk_payments',
         params: JSON.generate('payer_firm_uuid' => payer, 'payments' => payments),
         headers: headers
  end

  def raise_payee_to_ceiling
    connection.exec_query(
      'UPDATE firms SET balance_cents = $1 WHERE uuid = $2', 'ceiling',
      [ ActiveRecord::Relation::QueryAttribute.new('b', MAX_C, ActiveRecord::Type::BigInteger.new),
        ActiveRecord::Relation::QueryAttribute.new('u', PAYEE_I, ActiveRecord::Type::String.new) ]
    )
  end

  # The five business-rule reasons contracts/openapi.yaml's 422 enumerates,
  # plus self-payment, which is the one that needs no stored data.
  DENIALS = {
    insufficient_funds: -> { submit(payer: PAYER_I, payments: [ payment(PAYEE_I, '60000') ]) },
    unknown_payer: -> { submit(payer: NOBODY_I, payments: [ payment(PAYEE_I) ]) },
    unknown_payee: -> { submit(payer: PAYER_I, payments: [ payment(NOBODY_I) ]) },
    self_payment: -> { submit(payer: PAYER_I, payments: [ payment(PAYER_I) ]) },
    payee_ceiling: -> { raise_payee_to_ceiling; submit(payer: PAYER_I, payments: [ payment(PAYEE_I, '1') ]) }
  }.freeze

  # Everything a caller can observe, with the one field allowed to differ
  # removed. Date and ETag are transport noise, not disclosure.
  def observable
    {
      status: response.status,
      body: response.body,
      headers: response.headers.to_h
        .except('X-Request-ID', 'x-request-id', 'Date', 'date', 'ETag', 'etag')
        .transform_keys(&:downcase)
        .sort
        .to_h
    }
  end

  describe 'all five denials' do
    it 'each answers 422' do
      DENIALS.each do |reason, request|
        instance_exec(&request)

        expect(response.status).to eq(422), "#{reason} answered #{response.status}"
      end
    end

    it 'are byte-for-byte identical, headers included (SC-008)' do
      observed = DENIALS.map do |reason, request|
        instance_exec(&request)
        [ reason, observable ]
      end.to_h

      distinct = observed.values.uniq

      expect(distinct.length).to eq(1),
        "denials are distinguishable: #{observed.inspect}"
    end

    it 'each has an empty body' do
      DENIALS.each do |reason, request|
        instance_exec(&request)

        expect(response.body).to eq(''), "#{reason} returned a body"
      end
    end

    it 'leak no reason word into any header' do
      DENIALS.each_key do |reason|
        instance_exec(&DENIALS[reason])
        header_text = response.headers.to_h.map { |k, v| "#{k}:#{v}" }.join("\n").downcase

        reason.to_s.split('_').each do |word|
          expect(header_text).not_to include(word), "#{reason} leaked #{word.inspect}"
        end
      end
    end
  end

  describe 'only the correlation id differs' do
    it 'echoes the caller id on a denial' do
      submit(payer: PAYER_I, payments: [ payment(PAYEE_I, '60000') ], correlation_id: 'mine')

      expect(response.headers['X-Request-ID']).to eq('mine')
    end

    it 'has a value depending on the request and never on the reason' do
      submit(payer: PAYER_I, payments: [ payment(PAYEE_I, '60000') ], correlation_id: 'same-id')
      funds = response.headers['X-Request-ID']

      submit(payer: PAYER_I, payments: [ payment(PAYER_I) ], correlation_id: 'same-id')
      self_pay = response.headers['X-Request-ID']

      expect(funds).to eq(self_pay)
    end
  end

  describe 'the reason is in the log, for each of the five (FR-011a)' do
    def logged_reason
      sink.string.each_line.filter_map { |l| JSON.parse(l) rescue nil }
        .select { |h| h.is_a?(Hash) && h.key?('outcome') }
        .last&.fetch('reason', nil)
    end

    DENIALS.each_key do |reason|
      it "records #{reason}" do
        instance_exec(&DENIALS[reason])

        expect(logged_reason).not_to be_nil,
          "#{reason} produced a 422 with no reason in the log"
      end
    end

    it 'records a distinct reason for self-payment' do
      instance_exec(&DENIALS[:self_payment])

      expect(logged_reason).to eq('self_payment')
    end

    it 'advances a counter for self-payment' do
      instance_exec(&DENIALS[:self_payment])

      expect(Counters.snapshot[:self_payment]).to eq(1)
    end
  end

  describe 'a self-payment denial locks no row (US4 scenario 28)' do
    def sql_during(&block)
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end
      block.call
      ActiveSupport::Notifications.unsubscribe(subscriber)
      queries
    end

    it 'uses no connection for a stored-data read' do
      # Stage 4 precedes the transaction, so a request denied here never
      # acquires a lock and never reaches the database at all.
      queries = sql_during { instance_exec(&DENIALS[:self_payment]) }

      expect(queries).to be_empty
    end

    it 'is denied even when the request is otherwise applicable' do
      submit(payer: PAYER_I, payments: [ payment(OTHER_I), payment(PAYER_I.upcase) ])

      expect(response).to have_http_status(:unprocessable_content)
      expect(connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end
  end

  describe 'every 400 locks no row either' do
    def sql_during_raw(raw)
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end
      post '/bulk_payments', params: raw, headers: { 'CONTENT_TYPE' => 'application/json' }
      ActiveSupport::Notifications.unsubscribe(subscriber)
      queries
    end

    {
      'a malformed body' => 'not json',
      'an unknown field' => '{"payer_firm_uuid":"a","payments":[],"currency":"EUR"}',
      'an empty list' => '{"payer_firm_uuid":"a","payments":[]}',
      'a bad amount' => '{"payer_firm_uuid":"a","payments":[{"amount":"x","payee_firm_uuid":"b","description":"d"}]}',
      'an over-limit amount' => '{"payer_firm_uuid":"a","payments":[{"amount":"21474836.48","payee_firm_uuid":"b","description":"d"}]}',
      'a blank description' => '{"payer_firm_uuid":"a","payments":[{"amount":"1","payee_firm_uuid":"b","description":"  "}]}'
    }.each do |label, raw|
      it "uses no connection for #{label}" do
        expect(sql_during_raw(raw)).to be_empty
      end
    end
  end
end
