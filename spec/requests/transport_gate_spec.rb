require 'rails_helper'

# FR-009d, FR-009e, research.md section 2.
#
# Stage 1 of research.md section 4: decided from the transport alone, before the
# body is read and long before any connection is checked out.
RSpec.describe 'the transport gate', type: :request do
  FOUR_MIB = 4 * 1024 * 1024

  def json_body = '{"payer_firm_uuid":"a","payments":[]}'

  describe 'the content type, through the real stack' do
    it 'answers 415 when Content-Type is absent' do
      post '/bulk_payments', params: json_body, headers: { 'CONTENT_TYPE' => nil }

      expect(response).to have_http_status(:unsupported_media_type)
    end

    it 'answers 415 for text/plain' do
      post '/bulk_payments', params: json_body, headers: { 'CONTENT_TYPE' => 'text/plain' }

      expect(response).to have_http_status(:unsupported_media_type)
    end

    it 'answers 415 for application/x-www-form-urlencoded' do
      post '/bulk_payments', params: json_body,
           headers: { 'CONTENT_TYPE' => 'application/x-www-form-urlencoded' }

      expect(response).to have_http_status(:unsupported_media_type)
    end

    it 'does not answer 415 for application/json' do
      post '/bulk_payments', params: json_body, headers: { 'CONTENT_TYPE' => 'application/json' }

      expect(response).not_to have_http_status(:unsupported_media_type)
    end

    it 'does not answer 415 for application/json with a charset parameter' do
      post '/bulk_payments', params: json_body,
           headers: { 'CONTENT_TYPE' => 'application/json; charset=utf-8' }

      expect(response).not_to have_http_status(:unsupported_media_type)
    end

    it 'still carries the correlation id on a 415 (FR-019)' do
      post '/bulk_payments', params: json_body, headers: { 'CONTENT_TYPE' => 'text/plain' }

      expect(response.headers['X-Request-ID']).to be_present
    end
  end

  describe 'the body ceiling, through the real stack' do
    it 'answers 413 for a body one byte over 4 MiB' do
      oversized = 'x' * (FOUR_MIB + 1)

      post '/bulk_payments', params: oversized, headers: { 'CONTENT_TYPE' => 'application/json' }

      expect(response).to have_http_status(:content_too_large)
    end

    it 'does not answer 413 for a body of exactly 4 MiB' do
      # The ceiling is "over 4 MiB", so 4 MiB itself is admitted and refused
      # later, on its content, as a 400.
      at_limit = 'x' * FOUR_MIB

      post '/bulk_payments', params: at_limit, headers: { 'CONTENT_TYPE' => 'application/json' }

      expect(response).not_to have_http_status(:content_too_large)
    end

    it 'checks the content type before the size, so an oversized text/plain is 415' do
      oversized = 'x' * (FOUR_MIB + 1)

      post '/bulk_payments', params: oversized, headers: { 'CONTENT_TYPE' => 'text/plain' }

      expect(response).to have_http_status(:unsupported_media_type)
    end
  end

  describe 'other paths and methods pass through untouched' do
    it 'does not answer 415 for a GET on the endpoint' do
      get '/bulk_payments'

      expect(response).not_to have_http_status(:unsupported_media_type)
    end

    it 'does not answer 415 for a POST to another path with no content type' do
      post '/something-else', headers: { 'CONTENT_TYPE' => nil }

      expect(response).not_to have_http_status(:unsupported_media_type)
    end
  end

  # The three claims below cannot be seen from a response: one is about an env
  # key, one about a string's encoding, and one about how much of the input was
  # consumed. The middleware is therefore driven directly, with a recording
  # input, which is the only way to assert that an oversized body was *not read
  # to its end* rather than merely refused.
  describe 'driven directly' do
    # Counts what was actually consumed, and is far larger than the ceiling.
    class RecordingInput
      attr_reader :bytes_read

      def initialize(total)
        @total = total
        @bytes_read = 0
      end

      def read(length = nil, _buffer = nil)
        remaining = @total - @bytes_read
        return nil if remaining <= 0

        n = length.nil? ? remaining : [ length, remaining ].min
        @bytes_read += n
        'x' * n
      end
    end

    def env_for(input, content_type: 'application/json', path: '/bulk_payments', method: 'POST')
      {
        'REQUEST_METHOD' => method,
        'PATH_INFO' => path,
        'CONTENT_TYPE' => content_type,
        'rack.input' => input
      }
    end

    def downstream
      ->(env) { [ 200, {}, [ env[RawBodyGate::ENV_RAW_BODY].to_s ] ] }
    end

    it 'stores the raw bytes under an env key' do
      captured = nil
      app = RawBodyGate.new(->(env) { captured = env[RawBodyGate::ENV_RAW_BODY]; [ 200, {}, [] ] })

      app.call(env_for(StringIO.new(json_body)))

      expect(captured).to eq(json_body)
    end

    it 'leaves the bytes binary-encoded, never transcoded or parsed' do
      captured = nil
      app = RawBodyGate.new(->(env) { captured = env[RawBodyGate::ENV_RAW_BODY]; [ 200, {}, [] ] })

      app.call(env_for(StringIO.new(json_body)))

      expect(captured.encoding).to eq(Encoding::BINARY)
    end

    it 'preserves bytes that are not valid UTF-8, leaving the refusal to the reader' do
      invalid = "{\"a\":\"\x80\"}".b
      captured = nil
      app = RawBodyGate.new(->(env) { captured = env[RawBodyGate::ENV_RAW_BODY]; [ 200, {}, [] ] })

      app.call(env_for(StringIO.new(invalid)))

      expect(captured.bytes).to eq(invalid.bytes)
    end

    it 'answers 413 without reading an oversized body to its end (FR-009e)' do
      input = RecordingInput.new(64 * 1024 * 1024)
      app = RawBodyGate.new(downstream)

      status, = app.call(env_for(input))

      expect(status).to eq(413)
      expect(input.bytes_read).to be < 64 * 1024 * 1024
    end

    it 'stops within one chunk of the ceiling rather than near the body size' do
      # The sharp form of the claim: an oversized body costs the platform no
      # more than its first bytes, so a caller cannot make the service read
      # 64 MiB by announcing 64 MiB.
      input = RecordingInput.new(64 * 1024 * 1024)
      app = RawBodyGate.new(downstream)

      app.call(env_for(input))

      expect(input.bytes_read).to be <= FOUR_MIB + RawBodyGate::CHUNK_BYTES
    end

    it 'passes a POST to another path through without consuming its body' do
      input = RecordingInput.new(1024)
      app = RawBodyGate.new(downstream)

      status, = app.call(env_for(input, path: '/something-else'))

      expect(status).to eq(200)
      expect(input.bytes_read).to eq(0)
    end

    it 'passes a GET on the endpoint through without consuming its body' do
      input = RecordingInput.new(1024)
      app = RawBodyGate.new(downstream)

      app.call(env_for(input, method: 'GET'))

      expect(input.bytes_read).to eq(0)
    end

    it 'answers 415 without consuming the body at all (FR-009d)' do
      input = RecordingInput.new(1024)
      app = RawBodyGate.new(downstream)

      status, = app.call(env_for(input, content_type: 'text/plain'))

      expect(status).to eq(415)
      expect(input.bytes_read).to eq(0)
    end
  end
end
