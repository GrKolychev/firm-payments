require 'rails_helper'

# FR-019, FR-019a, research.md §7.
#
# The id is asserted on a response the application does not generate — there is
# no endpoint yet, so these are framework 404s. That is deliberate: FR-019
# requires the id on *every* response without exception, including the ones the
# framework produces, which is why the middleware sits at the very top of the
# stack rather than in a controller.
RSpec.describe 'the correlation id', type: :request do
  GENERATED_ID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

  def echoed_id
    response.headers['X-Request-ID']
  end

  def get_with_id(value)
    get '/no-such-path', headers: value.nil? ? {} : { 'X-Request-ID' => value }
  end

  describe 'a value the platform accepts' do
    it 'echoes it back unchanged' do
      get_with_id('3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41')

      expect(echoed_id).to eq('3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41')
    end

    it 'accepts any printable ASCII, not only word characters' do
      # A correlation id is a diagnostic. Narrowing the accepted set further
      # than FR-019a states would silently discard ids the contract admits.
      get_with_id('trace id 42 / span #7')

      expect(echoed_id).to eq('trace id 42 / span #7')
    end

    it 'accepts a value of exactly 128 characters' do
      boundary = 'a' * 128
      get_with_id(boundary)

      expect(echoed_id).to eq(boundary)
    end
  end

  describe 'a value the platform replaces' do
    it 'generates one when the header is absent' do
      get_with_id(nil)

      expect(echoed_id).to match(GENERATED_ID)
    end

    it 'generates one when the value is longer than 128 characters' do
      get_with_id('a' * 129)

      expect(echoed_id).to match(GENERATED_ID)
    end

    it 'generates one when the value carries a character outside printable ASCII' do
      get_with_id("traceé")

      expect(echoed_id).to match(GENERATED_ID)
    end

    it 'generates one when the value carries a control character' do
      get_with_id("trace\tid")

      expect(echoed_id).to match(GENERATED_ID)
    end

    it 'does not fail the request for carrying a bad id' do
      # Replacement rather than rejection: research.md §7. The status is the one
      # the path would have produced anyway.
      get_with_id('a' * 129)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'log-line integrity (FR-019a)' do
    it 'never lets a caller split a log line' do
      # The value is written into log lines, where a newline would let a caller
      # forge entries. The id the platform actually uses is the one it echoes,
      # so asserting on the echoed value asserts on what reaches the log.
      get_with_id("real-id\nlevel=INFO outcome=applied amount=99999999")

      expect(echoed_id).to match(GENERATED_ID)
      expect(echoed_id).not_to include("\n")
      expect(echoed_id).not_to include('outcome=applied')
    end

    it 'never lets a caller split a log line with a carriage return' do
      get_with_id("real-id\r\nlevel=INFO outcome=applied")

      expect(echoed_id).to match(GENERATED_ID)
    end
  end

  # T090, completing quickstart.md scenario 9 now that 500 and 503 exist.
  #
  # FR-019 admits no exception: the id is echoed on *every* response and appears
  # on every log line. Five statuses, both halves asserted for each.
  describe 'all five statuses carry the id (FR-019)' do
    PAYER_V = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
    PAYEE_V = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

    let(:sink) { StringIO.new }

    around do |example|
      original = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(sink)
      example.run
    ensure
      Rails.logger = original
    end

    before { load Rails.root.join('db/seeds.rb').to_s }

    def post_body(raw, id)
      post '/bulk_payments', params: raw,
           headers: { 'CONTENT_TYPE' => 'application/json', 'X-Request-ID' => id }
    end

    def valid_raw(amount)
      JSON.generate(
        'payer_firm_uuid' => PAYER_V,
        'payments' => [ { 'amount' => amount, 'payee_firm_uuid' => PAYEE_V,
                          'description' => 'Referral fee' } ]
      )
    end

    def structured_lines
      sink.string.each_line.filter_map { |l| JSON.parse(l) rescue nil }
        .select { |h| h.is_a?(Hash) && h.key?('outcome') }
    end

    # The classification of 500 against 503 is asserted by T082, T084 and T086.
    # Here the service is made to return each outcome so this file can stay
    # about the id rather than re-testing the classifier.
    def stub_outcome(status)
      outcome = BulkPaymentService::Outcome.new(status, nil, SecureRandom.uuid)
      allow(BulkPaymentService).to receive(:call) do |_validated, correlation_id:|
        StructuredLog.emit(correlation_id: correlation_id, outcome: status.to_s)
        outcome
      end
    end

    CASES = {
      201 => -> { post_body(valid_raw('100'), 'id-201') },
      400 => -> { post_body('not json', 'id-400') },
      422 => -> { post_body(valid_raw('60000'), 'id-422') },
      500 => -> { stub_outcome(:indeterminate); post_body(valid_raw('100'), 'id-500') },
      503 => -> { stub_outcome(:retry_safe); post_body(valid_raw('100'), 'id-503') }
    }.freeze

    CASES.each do |status, request|
      it "answers #{status} for its case" do
        instance_exec(&request)

        expect(response.status).to eq(status)
      end

      it "echoes the caller id on a #{status}" do
        instance_exec(&request)

        expect(response.headers['X-Request-ID']).to eq("id-#{status}")
      end

      it "puts the id on the log line for a #{status}" do
        instance_exec(&request)

        expect(structured_lines.map { |l| l['correlation_id'] }).to include("id-#{status}")
      end

      it "writes exactly one structured line for a #{status}" do
        # research.md section 10: one line per request, not none and not two.
        instance_exec(&request)

        expect(structured_lines.length).to eq(1)
      end
    end

    it 'generates an id for every one of the five when none is sent' do
      [ valid_raw('100'), 'not json', valid_raw('60000') ].each do |raw|
        post '/bulk_payments', params: raw, headers: { 'CONTENT_TYPE' => 'application/json' }

        expect(response.headers['X-Request-ID']).to match(GENERATED_ID)
      end
    end

    it 'carries the id on 404, 405, 413 and 415 as well, which the contract also requires' do
      get '/no-such-path', headers: { 'X-Request-ID' => 'id-404' }
      expect(response.headers['X-Request-ID']).to eq('id-404')

      get '/bulk_payments', headers: { 'X-Request-ID' => 'id-405' }
      expect(response.headers['X-Request-ID']).to eq('id-405')

      post '/bulk_payments', params: 'x' * (4 * 1024 * 1024 + 1),
           headers: { 'CONTENT_TYPE' => 'application/json', 'X-Request-ID' => 'id-413' }
      expect(response.headers['X-Request-ID']).to eq('id-413')

      post '/bulk_payments', params: '{}',
           headers: { 'CONTENT_TYPE' => 'text/plain', 'X-Request-ID' => 'id-415' }
      expect(response.headers['X-Request-ID']).to eq('id-415')
    end
  end
end
