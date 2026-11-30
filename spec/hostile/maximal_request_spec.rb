require 'rails_helper'

# FR-002a, FR-002c, FR-009d, FR-009e, FR-013b.
#
# **The three limits are independent, and this is where that shows.** FR-002c's
# ~2 MB figure is what four bytes per character yields, but a non-BMP code point
# written as a surrogate escape pair costs twelve ASCII bytes on the wire
# (`😀`). So a request sitting exactly on all three stated limits —
# 1,000 payments, 500 code points each — is roughly 6.1 MB and is well past the
# 4 MiB gate.
#
# A caller cannot therefore reach all three limits at once, and the one that
# answers is the body ceiling.
RSpec.describe 'a request at every limit at once', type: :request do
  PAYER_M = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_M = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  FOUR_MIB_M = 4 * 1024 * 1024

  # One non-BMP code point written as a surrogate escape pair, as JSON requires
  # for anything outside the BMP: twelve ASCII bytes on the wire.
  #
  # Built from an explicit backslash byte rather than written as a literal. A
  # literal "\ud83d\ude00" in source is liable to be collapsed into the
  # character itself by an editor or a tool, and that silently turns a 12-byte
  # escape into a 4-byte character - which is exactly the confusion this file
  # exists to pin down. The first example below asserts the width, so the
  # collapse cannot happen unnoticed.
  BACKSLASH = 92.chr
  SURROGATE_PAIR = "#{BACKSLASH}ud83d#{BACKSLASH}ude00".freeze

  # 500 code points as escape pairs: 6,000 bytes.
  MAXIMAL_DESCRIPTION = (SURROGATE_PAIR * 500).freeze

  # The same 500 code points sent as raw UTF-8 instead: 2,000 bytes, which is
  # FR-002c's ~2 MB figure at 1,000 payments.
  RAW_UTF8_DESCRIPTION = ([ 0x1F600 ].pack('U') * 500).freeze

  # 1,000 payments, every field at its stated limit.
  def maximal_body
    @maximal_body ||= begin
      one = %({"amount":"21474836.47","payee_firm_uuid":"#{PAYEE_M}",) +
            %("description":"#{MAXIMAL_DESCRIPTION}"})
      %({"payer_firm_uuid":"#{PAYER_M}","payments":[) + Array.new(1_000) { one }.join(',') + ']}'
    end
  end

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(raw)
    post '/bulk_payments', params: raw, headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  describe 'the arithmetic the three limits imply' do
    it 'puts one escape pair at twelve bytes' do
      expect(SURROGATE_PAIR.bytesize).to eq(12)
    end

    it 'puts one maximal description at 6,000 bytes on the wire' do
      expect(MAXIMAL_DESCRIPTION.bytesize).to eq(6_000)
    end

    it 'puts the same 500 code points at 2,000 bytes when sent as raw UTF-8' do
      # Three times smaller, which is the whole asymmetry: the same request
      # is over the ceiling in one encoding and under it in the other.
      expect(RAW_UTF8_DESCRIPTION.bytesize).to eq(2_000)
    end

    it 'puts the whole request past 4 MiB' do
      expect(maximal_body.bytesize).to be > FOUR_MIB_M
    end

    it 'reports the measured size' do
      puts "    [maximal body: #{maximal_body.bytesize} bytes " \
           "(#{(maximal_body.bytesize / 1024.0 / 1024.0).round(2)} MiB), " \
           "ceiling #{FOUR_MIB_M} bytes]"

      expect(maximal_body.bytesize).to be > 6_000_000
    end

    it 'is well past it, not marginally — roughly 1.5 times the ceiling' do
      expect(maximal_body.bytesize).to be > (FOUR_MIB_M * 1.4)
    end
  end

  describe 'the response' do
    before { submit(maximal_body) }

    it 'is 413 from the gate' do
      expect(response).to have_http_status(:content_too_large)
    end

    it 'is not 400, so no field validation ran' do
      # A 400 would mean the body reached DocumentReader or ContractValidator,
      # which is what the gate exists to prevent for an oversized body.
      expect(response).not_to have_http_status(:bad_request)
    end

    it 'has an empty body, carrying no field path or rule' do
      expect(response.body).to eq('')
    end

    it 'still carries a correlation id' do
      expect(response.headers['X-Request-ID']).to be_present
    end

    it 'persists nothing' do
      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end
  end

  describe 'no validation and no database work happened' do
    it 'issues no SQL' do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end

      submit(maximal_body)

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty
    end

    it 'never calls the contract validator' do
      # The sharp form of "before any field validation runs": if the gate let
      # the body through, this would be called with 1,000 payments to check.
      allow(ContractValidator).to receive(:validate).and_call_original

      submit(maximal_body)

      expect(ContractValidator).not_to have_received(:validate)
    end

    it 'never calls the document reader' do
      allow(DocumentReader).to receive(:read).and_call_original

      submit(maximal_body)

      expect(DocumentReader).not_to have_received(:read)
    end
  end

  # The request spec cannot see how much of the input was consumed, so the gate
  # is also driven directly with this exact body (FR-009e).
  describe 'the body is not read to its end (FR-009e)' do
    class CountingInput
      attr_reader :bytes_read

      def initialize(content)
        @content = content
        @offset = 0
        @bytes_read = 0
      end

      def read(length = nil, _buffer = nil)
        return nil if @offset >= @content.bytesize

        n = length.nil? ? (@content.bytesize - @offset) : length
        chunk = @content.byteslice(@offset, n)
        @offset += chunk.bytesize
        @bytes_read += chunk.bytesize
        chunk
      end
    end

    it 'stops within one chunk of the ceiling' do
      input = CountingInput.new(maximal_body)
      app = RawBodyGate.new(->(_env) { [ 200, {}, [] ] })

      status, = app.call(
        'REQUEST_METHOD' => 'POST', 'PATH_INFO' => '/bulk_payments',
        'CONTENT_TYPE' => 'application/json', 'rack.input' => input
      )

      expect(status).to eq(413)
      expect(input.bytes_read).to be <= FOUR_MIB_M + RawBodyGate::CHUNK_BYTES
    end

    it 'leaves most of the body unread' do
      input = CountingInput.new(maximal_body)
      app = RawBodyGate.new(->(_env) { [ 200, {}, [] ] })

      app.call(
        'REQUEST_METHOD' => 'POST', 'PATH_INFO' => '/bulk_payments',
        'CONTENT_TYPE' => 'application/json', 'rack.input' => input
      )

      puts "    [read #{input.bytes_read} of #{maximal_body.bytesize} bytes before refusing]"
      expect(input.bytes_read).to be < maximal_body.bytesize
    end
  end

  describe 'the same request in raw UTF-8 is under the ceiling' do
    # The complement, and the reason the three limits are genuinely
    # independent: the gate measures bytes, not code points or payments. A
    # caller sending the identical 500 code points per payment as raw UTF-8
    # produces FR-002c's ~2 MB and is NOT refused by the gate at all - it goes
    # on to be validated and decided on its merits.
    def raw_utf8_body
      @raw_utf8_body ||= begin
        one = %({"amount":"21474836.47","payee_firm_uuid":"#{PAYEE_M}",) +
              %("description":"#{RAW_UTF8_DESCRIPTION}"})
        %({"payer_firm_uuid":"#{PAYER_M}","payments":[) +
          Array.new(1_000) { one }.join(',') + ']}'
      end
    end

    it 'measures about 2 MB, under the 4 MiB ceiling' do
      puts "    [raw UTF-8 body: #{raw_utf8_body.bytesize} bytes "            "(#{(raw_utf8_body.bytesize / 1024.0 / 1024.0).round(2)} MiB)]"

      expect(raw_utf8_body.bytesize).to be < FOUR_MIB_M
    end

    it 'is not refused by the gate' do
      submit(raw_utf8_body)

      expect(response).not_to have_http_status(:content_too_large)
    end

    it 'is decided on its merits instead — denied for funds, not for size' do
      submit(raw_utf8_body)

      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe 'each limit alone is still reachable' do
    it 'accepts 1,000 payments with short descriptions' do
      one = %({"amount":"1","payee_firm_uuid":"#{PAYEE_M}","description":"d"})
      body = %({"payer_firm_uuid":"#{PAYER_M}","payments":[) +
             Array.new(1_000) { one }.join(',') + ']}'

      submit(body)

      expect(response).to have_http_status(:created)
    end

    it 'accepts one payment with a 500-code-point description' do
      one = %({"amount":"1","payee_firm_uuid":"#{PAYEE_M}",) +
            %("description":"#{MAXIMAL_DESCRIPTION}"})
      submit(%({"payer_firm_uuid":"#{PAYER_M}","payments":[) + one + ']}')

      expect(response).to have_http_status(:created)
    end
  end
end
