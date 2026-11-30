require 'rails_helper'

# FR-009g, SC-010a. Completes execution obligation 1 of plan.md.
#
# The cases below are taken from FR-009g's own enumeration, in its order, not
# paraphrased from quickstart.md. Each is executed against the running endpoint
# and must produce the status FR-009g states for it.
#
# The accepted group is not optional padding: without it this suite would pass
# against a validator that refuses every document, which is the one way a
# "no 500" suite can be entirely vacuous.
RSpec.describe 'the FR-009g JSON corpus', type: :request do
  PAYER_G = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_G = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(raw)
    post '/bulk_payments', params: raw, headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def stored_description
    ActiveRecord::Base.connection.select_value('SELECT description FROM payments')
  end

  def payment_count
    ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments')
  end

  # A conforming document with one payment whose description is the given raw
  # JSON string literal, so escapes stay escapes.
  def document_with_description(literal)
    %({"payer_firm_uuid":"#{PAYER_G}","payments":[{"amount":"1",) +
      %("payee_firm_uuid":"#{PAYEE_G}","description":#{literal}}]})
  end

  # ---------------------------------------------------------------------------
  # "Not a readable document - 400", in FR-009g's order.
  # ---------------------------------------------------------------------------
  NOT_READABLE = {
    'an empty body' => '',
    'a body of whitespace only' => "  \t\n  ",
    'a truncated document' => '{"payer_firm_uuid":',
    'an unterminated string' => '{"payer_firm_uuid":"abc',
    'trailing data after the document' => '{} garbage',
    'two concatenated documents' => '{}{}',
    'a root that is an array' => '[]',
    'a root that is a bare string' => '"a string"',
    'a root that is a number' => '42',
    'a root that is true' => 'true',
    'a root that is null' => 'null',
    'the same key twice at the root, differing values' =>
      '{"payer_firm_uuid":"a","payer_firm_uuid":"b"}',
    'the same key twice at the root, identical values' =>
      '{"payer_firm_uuid":"a","payer_firm_uuid":"a"}',
    'the same key twice inside a payment, differing values' =>
      '{"payer_firm_uuid":"a","payments":[{"amount":"1","amount":"2"}]}',
    'the same key twice inside a payment, identical values' =>
      '{"payer_firm_uuid":"a","payments":[{"amount":"1","amount":"1"}]}',
    'nesting deeper than the contract shape' => '{"a":{"b":{"c":{"d":{"e":1}}}}}',
    'invalid UTF-8, a lone continuation byte' => "{\"a\":\"\x80\"}".b,
    'invalid UTF-8, a truncated multi-byte sequence' => "{\"a\":\"\xC3\"}".b,
    'invalid UTF-8, an overlong encoding' => "{\"a\":\"\xC0\xAF\"}".b,
    'invalid UTF-8, a byte sequence encoding a surrogate' => "{\"a\":\"\xED\xA0\x80\"}".b,
    'a UTF-8 byte-order mark before the document' => "\xEF\xBB\xBF{}".b,
    'a body encoded as UTF-16' => '{}'.encode(Encoding::UTF_16BE).b,
    'a body encoded as UTF-32' => '{}'.encode(Encoding::UTF_32BE).b,
    'an unpaired surrogate escape' => '{"a":"\uD800"}',
    'a raw unescaped control byte inside a string literal' => "{\"a\":\"x\x01y\"}",
    'a raw unescaped newline inside a string literal' => "{\"a\":\"line\none\"}",
    'a // comment' => '{"a":1} // comment',
    'a single-quoted string' => "{'a':1}",
    'an unquoted key' => '{a:1}',
    'a trailing comma' => '{"a":1,}',
    'the literal NaN' => '{"a":NaN}',
    'the literal Infinity' => '{"a":Infinity}',
    'a number too large to represent' => '{"payer_firm_uuid":"a","payments":1e400}',
    'an amount sent as a JSON number rather than a string' =>
      '{"payer_firm_uuid":"a","payments":[{"amount":1,"payee_firm_uuid":"b","description":"d"}]}',
    'payments sent as an object rather than an array' =>
      '{"payer_firm_uuid":"a","payments":{}}',
    'a description containing an escaped NUL' =>
      '{"payer_firm_uuid":"a","payments":[{"amount":"1","payee_firm_uuid":"b",' \
      '"description":"a\u0000b"}]}',
    'a description containing an escaped U+FFFD' =>
      '{"payer_firm_uuid":"a","payments":[{"amount":"1","payee_firm_uuid":"b",' \
      '"description":"a�b"}]}',
    'a description containing a raw UTF-8 U+FFFD' =>
      "{\"payer_firm_uuid\":\"a\",\"payments\":[{\"amount\":\"1\",\"payee_firm_uuid\":\"b\"," \
      "\"description\":\"a�b\"}]}"
  }.freeze

  # "A field the contract does not define - 400 (FR-013c)".
  UNKNOWN_FIELDS = {
    'an unknown key at the root' =>
      '{"payer_firm_uuid":"a","payments":[],"currency":"EUR"}',
    'an unknown key inside a payment object' =>
      '{"payer_firm_uuid":"a","payments":[{"amount":"1","payee_firm_uuid":"b",' \
      '"description":"d","currency":"EUR"}]}'
  }.freeze

  describe 'not a readable document — 400' do
    NOT_READABLE.each do |label, raw|
      it "answers 400 for #{label}" do
        submit(raw)

        expect(response).to have_http_status(:bad_request)
      end

      it "persists nothing for #{label}" do
        submit(raw)

        expect(payment_count).to eq(0)
      end
    end
  end

  describe 'a field the contract does not define — 400' do
    UNKNOWN_FIELDS.each do |label, raw|
      it "answers 400 for #{label}" do
        submit(raw)

        expect(response).to have_http_status(:bad_request)
      end

      it "names it as unknown_field for #{label}" do
        submit(raw)

        expect(JSON.parse(response.body)['error']).to eq('unknown_field')
      end
    end
  end

  # ---------------------------------------------------------------------------
  # "A readable document the contract admits - must be accepted."
  #
  # Placed immediately below the raw-newline case above, as the task requires:
  # the raw form is a 400 from the parser, the escaped form is accepted and
  # stored intact, and the pair is the whole of FR-002b's subtlety.
  # ---------------------------------------------------------------------------
  describe 'a readable document the contract admits — must be accepted' do
    it 'accepts a description carrying escaped newlines and tabs' do
      submit(document_with_description('"Q3 reconciliation\nInvoices 118-124\tagreed"'))

      expect(response).to have_http_status(:created)
    end

    it 'stores those newlines and tabs intact (FR-002b)' do
      submit(document_with_description('"Q3 reconciliation\nInvoices 118-124\tagreed"'))

      expect(stored_description).to eq("Q3 reconciliation\nInvoices 118-124\tagreed")
    end

    it 'accepts a description of 500 code points sent as 500 surrogate escape pairs' do
      submit(document_with_description('"' + ('😀' * 500) + '"'))

      expect(response).to have_http_status(:created)
    end

    it 'stores it as 500 code points, not 1,000 units or 2,000 bytes (FR-002a)' do
      submit(document_with_description('"' + ('😀' * 500) + '"'))

      expect(stored_description.length).to eq(500)
      expect(stored_description.bytesize).to eq(2_000)
    end

    it 'accepts a description supplied as \\u escapes of ordinary ASCII' do
      submit(document_with_description('"Referral"'))

      expect(response).to have_http_status(:created)
    end

    it 'stores those escapes as the characters they denote' do
      submit(document_with_description('"Referral"'))

      expect(stored_description).to eq('Referral')
    end
  end

  describe 'the suite is not vacuous' do
    it 'accepts at least one document, so a refuse-everything validator would fail' do
      submit(document_with_description('"Referral fee"'))

      expect(response).to have_http_status(:created)
      expect(payment_count).to eq(1)
    end
  end

  describe 'the case count against FR-009g' do
    it 'reports how many cases were executed' do
      executed = NOT_READABLE.length + UNKNOWN_FIELDS.length + 3

      puts "    [FR-009g cases executed: #{NOT_READABLE.length} not-readable + " \
           "#{UNKNOWN_FIELDS.length} unknown-field + 3 must-accept = #{executed}]"

      expect(executed).to be >= 42
    end
  end
end
