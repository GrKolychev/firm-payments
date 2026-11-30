require 'rails_helper'

# US4 scenarios 16-20 and 19a, FR-002a, FR-002b, data-model.md
# `payments.description`, quickstart.md scenario 6.
#
# The limit counts Unicode code points. The three ways to get that wrong are
# counting bytes, counting UTF-16 units, and counting after a transcode, and
# each is ruled out here by a case that only fails under that specific mistake.
RSpec.describe 'the description rules', type: :request do
  PAYER_D = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_D = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'

  before { load Rails.root.join('db/seeds.rb').to_s }

  # Sent as a raw string so an escape is an escape, not something Ruby expanded
  # before the request was built.
  def submit_raw(description_literal)
    raw = <<~JSON
      {"payer_firm_uuid":"#{PAYER_D}",
       "payments":[{"amount":"100","payee_firm_uuid":"#{PAYEE_D}",
                    "description":#{description_literal}}]}
    JSON
    post '/bulk_payments', params: raw, headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def submit(description)
    submit_raw(JSON.generate(description))
  end

  def body = JSON.parse(response.body)
  def stored = ActiveRecord::Base.connection.select_value('SELECT description FROM payments')

  describe 'the length limit' do
    it 'accepts exactly 500 ASCII characters' do
      submit('a' * 500)

      expect(response).to have_http_status(:created)
    end

    it 'stores all 500' do
      submit('a' * 500)

      expect(stored.length).to eq(500)
    end

    it 'refuses 501' do
      submit('a' * 501)

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('description_too_long')
    end

    it 'accepts 500 non-ASCII characters, so the limit is not counting bytes' do
      # 500 three-byte characters is 1,500 bytes. A byte limit would refuse
      # this, and a description in a non-Latin script would be silently shorter
      # than one in ASCII.
      submit([ 0x4E2D ].pack('U') * 500)

      expect(response).to have_http_status(:created)
    end

    it 'accepts 500 surrogate escape pairs, so it is not counting UTF-16 units (US4 scenario 19a)' do
      # 500 pairs is 500 code points and 2,000 bytes. Counting UTF-16 units
      # would reject it, and counting bytes would reject it four times over.
      submit_raw('"' + ('😀' * 500) + '"')

      expect(response).to have_http_status(:created)
    end

    it 'stores those 500 pairs as 500 code points' do
      submit_raw('"' + ('😀' * 500) + '"')

      expect(stored.length).to eq(500)
      expect(stored.bytesize).to eq(2_000)
    end

    it 'refuses 501 surrogate escape pairs' do
      submit_raw('"' + ('😀' * 501) + '"')

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('description_too_long')
    end
  end

  describe 'the non-blank rule' do
    it 'refuses an empty description' do
      submit('')

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('description_blank')
    end

    it 'refuses a description of only spaces' do
      submit('   ')

      expect(body['error']).to eq('description_blank')
    end

    it 'refuses a description of only escaped newlines and tabs' do
      # Whitespace-only, even though newlines and tabs are legitimate content.
      submit_raw('"\n\t\n"')

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('description_blank')
    end

    it 'accepts one non-whitespace character among whitespace' do
      submit_raw('"  \n x \t "')

      expect(response).to have_http_status(:created)
    end
  end

  describe 'the two forbidden characters' do
    it 'refuses an escaped NUL' do
      submit_raw('"before\u0000after"')

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('description_forbidden_character')
    end

    it 'never accepts a NUL with the character removed' do
      submit_raw('"before\u0000after"')

      expect(ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end

    it 'refuses U+FFFD' do
      submit_raw('"before�after"')

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('description_forbidden_character')
    end

    it 'refuses U+FFFD sent as raw UTF-8 bytes too' do
      submit("before�after")

      expect(body['error']).to eq('description_forbidden_character')
    end
  end

  describe 'newlines and tabs as content (FR-002b)' do
    it 'accepts an escaped newline' do
      submit_raw('"Q3 reconciliation\nInvoices 118-124"')

      expect(response).to have_http_status(:created)
    end

    it 'stores the newline intact' do
      submit_raw('"Q3 reconciliation\nInvoices 118-124"')

      expect(stored).to eq("Q3 reconciliation\nInvoices 118-124")
    end

    it 'accepts an escaped tab and stores it intact' do
      submit_raw('"column\tvalue"')

      expect(stored).to eq("column\tvalue")
    end

    it 'refuses a raw unescaped newline as invalid JSON, not as a description fault' do
      # research.md section 3 names this as one of the two cases most likely to
      # be got wrong: the raw form is a parse failure.
      submit_raw(%("line\none"))

      expect(response).to have_http_status(:bad_request)
      expect(body['error']).to eq('malformed_body')
    end
  end

  describe 'surrounding spaces are preserved (US4 scenario 20)' do
    it 'accepts a description with surrounding spaces' do
      submit('  Bookkeeping cleanup  ')

      expect(response).to have_http_status(:created)
    end

    it 'stores them, never trimmed or stripped' do
      submit('  Bookkeeping cleanup  ')

      expect(stored).to eq('  Bookkeeping cleanup  ')
    end
  end
end
