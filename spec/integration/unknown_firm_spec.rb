require 'rails_helper'

# US4 scenarios 4 and 5, research.md section 8 statement 2.
#
# An identifier naming no firm conforms to the contract perfectly — it is a
# string, and the contract states no UUID format rule (research.md section 6).
# So it is a business rule that refuses it, and the answer is a bare 422.
RSpec.describe 'a firm that does not exist', type: :request do
  PAYER_K = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_K = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  NOBODY = 'ffffffff-ffff-4fff-8fff-ffffffffffff'

  let(:connection) { ActiveRecord::Base.connection }

  before { load Rails.root.join('db/seeds.rb').to_s }

  def payment(payee, amount = '100')
    { 'amount' => amount, 'payee_firm_uuid' => payee, 'description' => 'Referral fee' }
  end

  def submit(payer:, payments:)
    post '/bulk_payments',
         params: JSON.generate('payer_firm_uuid' => payer, 'payments' => payments),
         headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def snapshot
    {
      firms: connection.exec_query('SELECT id, balance_cents, uuid FROM firms ORDER BY id').to_a,
      payments: connection.exec_query('SELECT * FROM payments ORDER BY id').to_a
    }
  end

  describe 'an unknown payer (US4 scenario 4)' do
    it 'denies with 422' do
      submit(payer: NOBODY, payments: [ payment(PAYEE_K) ])

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'says nothing about why' do
      submit(payer: NOBODY, payments: [ payment(PAYEE_K) ])

      expect(response.body).to eq('')
    end

    it 'does not disclose that the firm is unknown rather than short of funds' do
      # Two denials with different causes must be indistinguishable (FR-011).
      submit(payer: NOBODY, payments: [ payment(PAYEE_K) ])
      unknown = [ response.status, response.body ]

      # Within the per-payment limit, so this is a funds denial rather than a
      # contract fault. "99999999" would have been 400 amount_above_limit and
      # the comparison would have been meaningless.
      submit(payer: PAYER_K, payments: [ payment(PAYEE_K, '60000') ])
      broke = [ response.status, response.body ]

      expect(unknown).to eq(broke)
    end

    it 'persists nothing' do
      before_state = snapshot

      submit(payer: NOBODY, payments: [ payment(PAYEE_K) ])

      expect(snapshot).to eq(before_state)
    end
  end

  describe 'an unknown payee among valid ones (US4 scenario 5)' do
    let(:payments) { [ payment(PAYEE_K), payment(NOBODY), payment(PAYEE_K) ] }

    it 'denies with 422' do
      submit(payer: PAYER_K, payments: payments)

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'denies the whole request, including the payments whose payees do exist' do
      submit(payer: PAYER_K, payments: payments)

      expect(connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end

    it 'leaves the existing payee uncredited' do
      submit(payer: PAYER_K, payments: payments)

      expect(connection.select_value("SELECT balance_cents FROM firms WHERE uuid = '#{PAYEE_K}'"))
        .to eq(50_000)
    end

    it 'persists nothing' do
      before_state = snapshot

      submit(payer: PAYER_K, payments: payments)

      expect(snapshot).to eq(before_state)
    end
  end

  describe 'an identifier that is not a UUID at all (research.md section 6)' do
    it 'is denied 422 rather than producing a database error' do
      # With a TEXT column an unparseable identifier is simply a value matching
      # no row. A native uuid column would raise PG::InvalidTextRepresentation
      # at the bind — a caller-triggered 500, which FR-009b forbids.
      submit(payer: PAYER_K, payments: [ payment('not-a-uuid-at-all') ])

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'is denied for an empty identifier' do
      submit(payer: PAYER_K, payments: [ payment('') ])

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'is denied for an identifier carrying SQL' do
      submit(payer: PAYER_K, payments: [ payment("' OR 1=1 --") ])

      expect(response).to have_http_status(:unprocessable_content)
      expect(connection.select_value('SELECT count(*) FROM payments')).to eq(0)
    end

    it 'never answers 500 for any of them' do
      [ 'not-a-uuid', '', "' OR 1=1 --", 'x' * 400 ].each do |identifier|
        submit(payer: PAYER_K, payments: [ payment(identifier) ])

        expect(response.status).to eq(422), "#{identifier.inspect} produced #{response.status}"
      end
    end
  end

  describe 'letter case still finds the firm (FR-001a)' do
    it 'does not report an existing firm as unknown when sent upper-cased' do
      # Without the folding a firm that exists is reported unknown, and FR-011
      # makes that denial silent, so the caller could never find out why.
      submit(payer: PAYER_K.upcase, payments: [ payment(PAYEE_K.upcase) ])

      expect(response).to have_http_status(:created)
    end
  end
end
