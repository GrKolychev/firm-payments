require 'rails_helper'

# FR-011a, FR-011, FR-018d, research.md section 10.
#
# The reason for a denial exists in exactly one place: the log. It is not in the
# response, in any header, or anywhere a caller can reach. This spec asserts
# both halves of that — that it IS in the log, and that it is NOT in the
# response.
RSpec.describe 'denial logging', type: :request do
  PAYER_UUID = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_UUID = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  let(:sink) { StringIO.new }
  let(:connection) { ActiveRecord::Base.connection }

  around do |example|
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(sink)
    Counters.reset!
    example.run
  ensure
    Rails.logger = original
  end

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(amount, correlation_id: 'denial-log-test')
    body = {
      'payer_firm_uuid' => PAYER_UUID,
      'payments' => [ { 'amount' => amount, 'payee_firm_uuid' => PAYEE_UUID,
                        'description' => 'Bookkeeping cleanup' } ]
    }
    post '/bulk_payments', params: JSON.generate(body),
         headers: { 'CONTENT_TYPE' => 'application/json', 'X-Request-ID' => correlation_id }
  end

  # Only the JSON lines this service emits; the framework logs prose alongside.
  def structured_lines
    sink.string.each_line.filter_map do |line|
      JSON.parse(line) rescue nil
    end.select { |parsed| parsed.is_a?(Hash) && parsed.key?('outcome') }
  end

  describe 'an insufficient-funds denial' do
    it 'writes exactly one structured entry' do
      submit('50000.01')

      expect(structured_lines.length).to eq(1)
    end

    it 'names the reason' do
      submit('50000.01')

      expect(structured_lines.first['reason']).to eq('insufficient_funds')
    end

    it 'records the outcome as denied' do
      submit('50000.01')

      expect(structured_lines.first['outcome']).to eq('denied')
    end

    it 'carries the correlation id, so a caller report can be matched to it' do
      submit('50000.01', correlation_id: 'caller-supplied-id')

      expect(structured_lines.first['correlation_id']).to eq('caller-supplied-id')
    end

    it 'advances that reason\'s counter (FR-011a)' do
      submit('50000.01')

      expect(Counters.snapshot[:insufficient_funds]).to eq(1)
    end

    it 'advances the counter once per denial, not once per payment' do
      submit('50000.01')
      submit('50000.01')

      expect(Counters.snapshot[:insufficient_funds]).to eq(2)
    end
  end

  describe 'the reason appears nowhere in the response (FR-011)' do
    before { submit('50000.01') }

    it 'is not in the body' do
      expect(response.body).to eq('')
    end

    it 'is not in any header' do
      header_text = response.headers.to_h.map { |k, v| "#{k}: #{v}" }.join("\n")

      expect(header_text).not_to include('insufficient_funds')
      expect(header_text).not_to include('insufficient')
    end

    it 'leaves the status as the only thing a caller learns' do
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe 'an accepted request also produces one line (research.md section 10)' do
    it 'records the outcome as applied' do
      submit('1000')

      expect(structured_lines.first['outcome']).to eq('applied')
    end

    it 'carries the batch_id, so one lookup leads from the caller id to the rows (FR-018d)' do
      submit('1000')

      stored = connection.select_value('SELECT batch_id FROM payments LIMIT 1')
      expect(structured_lines.first['batch_id']).to eq(stored)
    end

    it 'names no reason' do
      submit('1000')

      expect(structured_lines.first.key?('reason')).to be(false)
    end

    it 'advances no denial counter' do
      submit('1000')

      expect(Counters.snapshot.values.sum).to eq(0)
    end
  end

  describe 'the description never reaches a log line (FR-002d)' do
    it 'is absent even though it is on the request' do
      # Now that a description may contain a newline, writing one into a log
      # would let a caller forge entries - the hazard FR-019a guards against for
      # the correlation id.
      submit('50000.01')

      expect(sink.string).not_to include('Bookkeeping cleanup')
    end
  end
end
