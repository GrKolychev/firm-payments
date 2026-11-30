require 'rails_helper'
require 'zlib'
require 'stringio'

# FR-009b, FR-009c, SC-010, quickstart.md scenario 5.
#
# The whole corpus FR-009c names, driven through the real endpoint. The claim is
# absolute: **no caller input produces a 500.** 500 means exactly one thing in
# this service — the platform does not know whether the payments were made — and
# an unhandled parser error would make that word meaningless.
#
# Every case also has to carry a correlation id (FR-019), because a response a
# caller cannot correlate is a response they cannot report.
RSpec.describe 'no caller input produces a 500', type: :request do
  PAYER_H = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_H = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(raw, headers: {})
    post '/bulk_payments', params: raw,
         headers: { 'CONTENT_TYPE' => 'application/json' }.merge(headers)
  end

  def valid_document
    {
      'payer_firm_uuid' => PAYER_H,
      'payments' => [ { 'amount' => '1', 'payee_firm_uuid' => PAYEE_H,
                        'description' => 'Referral fee' } ]
    }
  end

  # Each entry is a raw body. Names are the FR-009c wording.
  CORPUS = {
    'an empty body' => '',
    'a whitespace-only body' => "   \n\t ",
    'a truncated document' => '{"payer_firm_uuid":"a",',
    'an unterminated string' => '{"payer_firm_uuid":"a',
    'invalid UTF-8, lone continuation byte' => "{\"a\":\"\x80\"}".b,
    'invalid UTF-8, truncated sequence' => "{\"a\":\"\xC3\"}".b,
    'invalid UTF-8, overlong encoding' => "{\"a\":\"\xC0\xAF\"}".b,
    'invalid UTF-8, encoded surrogate' => "{\"a\":\"\xED\xA0\x80\"}".b,
    'deep nesting' => '{"a":' + ('[' * 200) + (']' * 200) + '}',
    'a number too large to represent' => '{"payer_firm_uuid":"a","payments":1e400}',
    'an enormous integer' => '{"payer_firm_uuid":"a","payments":' + ('9' * 5_000) + '}',
    'an array root' => '[]',
    'a bare-string root' => '"just a string"',
    'a numeric root' => '42',
    'a null root' => 'null',
    'a boolean root' => 'true',
    'trailing data' => '{} garbage',
    'two documents' => '{}{}',
    'a byte-order mark' => "\xEF\xBB\xBF{}".b,
    'a UTF-16 body' => '{}'.encode(Encoding::UTF_16BE).b,
    'amount twice' => '{"payer_firm_uuid":"a","payments":[{"amount":"1","amount":"2",' \
                      '"payee_firm_uuid":"b","description":"d"}]}',
    'a NUL in a description' => '{"payer_firm_uuid":"a","payments":[{"amount":"1",' \
                                '"payee_firm_uuid":"b","description":"a\u0000b"}]}',
    'a raw control byte in a string' => "{\"payer_firm_uuid\":\"a\x01b\"}",
    'single-quoted strings' => "{'a':1}",
    'unquoted keys' => '{a:1}',
    'a trailing comma' => '{"a":1,}',
    'NaN' => '{"a":NaN}',
    'Infinity' => '{"a":Infinity}',
    'a comment' => '{"a":1} // comment',
    'a deeply nested description' => '{"payer_firm_uuid":"a","payments":[{"amount":"1",' \
                                      '"payee_firm_uuid":"b","description":{"nested":"object"}}]}'
  }.freeze

  describe 'the enumerated corpus' do
    CORPUS.each do |label, raw|
      context "given #{label}" do
        before { submit(raw) }

        it 'is not 500' do
          expect(response.status).not_to eq(500)
        end

        it 'carries a correlation id' do
          expect(response.headers['X-Request-ID']).to be_present
        end

        it 'answers a status the contract names' do
          expect([ 201, 400, 404, 405, 413, 415, 422, 503 ]).to include(response.status)
        end
      end
    end
  end

  describe 'the wrong value type in each field, one at a time' do
    WRONG_VALUES = [ 42, 3.14, true, false, nil, [], {}, [ 1, 2 ], { 'a' => 'b' } ].freeze

    WRONG_VALUES.each do |value|
      it "survives payer_firm_uuid as #{value.inspect}" do
        submit(JSON.generate(valid_document.merge('payer_firm_uuid' => value)))

        expect(response.status).not_to eq(500)
      end

      it "survives payments as #{value.inspect}" do
        submit(JSON.generate(valid_document.merge('payments' => value)))

        expect(response.status).not_to eq(500)
      end

      %w[amount payee_firm_uuid description].each do |field|
        it "survives #{field} as #{value.inspect}" do
          document = valid_document
          document['payments'][0][field] = value
          submit(JSON.generate(document))

          expect(response.status).not_to eq(500)
        end
      end
    end
  end

  describe 'a body over 4 MiB' do
    it 'is 413, not 500' do
      submit('x' * (4 * 1024 * 1024 + 1))

      expect(response).to have_http_status(:content_too_large)
    end

    it 'is 413 even when it is valid JSON' do
      filler = 'a' * 500
      payments = Array.new(900) do
        { 'amount' => '1', 'payee_firm_uuid' => PAYEE_H, 'description' => filler }
      end
      big = JSON.generate('payer_firm_uuid' => PAYER_H, 'payments' => payments)

      submit(big + (' ' * (4 * 1024 * 1024)))

      expect(response).to have_http_status(:content_too_large)
    end
  end

  describe 'a Content-Encoding: gzip body' do
    # research.md section 2: the bytes are read before any decompression, so a
    # gzip body reaches validation as bytes that are not valid UTF-8 and is
    # answered 400 - the correct answer for a document the contract does not
    # define. This asserts nothing above the application expands it.
    let(:gzipped) do
      buffer = StringIO.new
      writer = Zlib::GzipWriter.new(buffer)
      writer.write(JSON.generate(valid_document))
      writer.close
      buffer.string
    end

    it 'is not 500' do
      submit(gzipped, headers: { 'HTTP_CONTENT_ENCODING' => 'gzip' })

      expect(response.status).not_to eq(500)
    end

    it 'is not applied — nothing above the application expanded it' do
      submit(gzipped, headers: { 'HTTP_CONTENT_ENCODING' => 'gzip' })

      expect(response).not_to have_http_status(:created)
    end

    it 'is 400, the answer for a document the contract does not define' do
      submit(gzipped, headers: { 'HTTP_CONTENT_ENCODING' => 'gzip' })

      expect(response).to have_http_status(:bad_request)
    end

    it 'wrote no payment row' do
      submit(gzipped, headers: { 'HTTP_CONTENT_ENCODING' => 'gzip' })

      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end
  end

  describe 'hostile headers' do
    it 'survives a correlation id of 8 KiB' do
      submit(JSON.generate(valid_document), headers: { 'X-Request-ID' => 'a' * 8_192 })

      expect(response.status).not_to eq(500)
    end

    it 'survives a correlation id of invalid UTF-8' do
      submit(JSON.generate(valid_document), headers: { 'X-Request-ID' => "\xC3".b })

      expect(response.status).not_to eq(500)
      expect(response.headers['X-Request-ID']).to be_present
    end

    it 'survives a Content-Type with a hostile parameter' do
      submit(JSON.generate(valid_document),
             headers: { 'CONTENT_TYPE' => 'application/json; charset=' + ('x' * 2_000) })

      expect(response.status).not_to eq(500)
    end
  end

  describe 'nothing in the corpus reached the database' do
    it 'wrote no payment row across the whole corpus' do
      CORPUS.each_value { |raw| submit(raw) }

      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end

    it 'left every balance untouched across the whole corpus' do
      before_balances = ActiveRecord::Base.connection
        .exec_query('SELECT uuid, balance_cents FROM firms ORDER BY id').to_a

      CORPUS.each_value { |raw| submit(raw) }

      after_balances = ActiveRecord::Base.connection
        .exec_query('SELECT uuid, balance_cents FROM firms ORDER BY id').to_a
      expect(after_balances).to eq(before_balances)
    end
  end
end
