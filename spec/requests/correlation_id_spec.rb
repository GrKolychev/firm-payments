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
end
