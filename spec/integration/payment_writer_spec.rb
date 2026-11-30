require 'rails_helper'

# research.md section 8 statement 6, data-model.md `payments.*`, FR-002b,
# FR-018c, US4 scenario 20.
RSpec.describe PaymentWriter do
  let(:connection) { ActiveRecord::Base.connection }

  BATCH = '7f3a91c4-2b8e-4d05-9a16-c0e4b7d82f39'

  before { load Rails.root.join('db/seeds.rb').to_s }

  def firm_id(uuid)
    connection.select_value(
      'SELECT id FROM firms WHERE uuid = $1', 'find firm',
      [ ActiveRecord::Relation::QueryAttribute.new('uuid', uuid, ActiveRecord::Type::String.new) ]
    )
  end

  let(:pinecrest) { firm_id('3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41') }
  let(:lopez) { firm_id('8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10') }
  let(:nair) { firm_id('e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25') }

  def row(payee_firm_id:, cents: 1, description: 'Referral fee')
    PaymentWriter::Row.new(payee_firm_id, cents, description)
  end

  def stored = connection.exec_query('SELECT * FROM payments ORDER BY id').to_a

  def capture_sql
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      statements << payload[:sql] unless payload[:name] == 'TRANSACTION'
    end
    yield
    statements
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'one statement writes every payment of the request' do
    it 'writes all three rows of the challenge sample' do
      described_class.insert(
        payer_firm_id: pinecrest, batch_id: BATCH,
        rows: [ row(payee_firm_id: nair, cents: 625_000),
                row(payee_firm_id: nair, cents: 580_050),
                row(payee_firm_id: lopez, cents: 120_075) ]
      )

      expect(stored.length).to eq(3)
    end

    it 'issues exactly one INSERT, not one per payment' do
      payer = pinecrest
      payee = lopez

      statements = capture_sql do
        described_class.insert(
          payer_firm_id: payer, batch_id: BATCH,
          rows: Array.new(5) { row(payee_firm_id: payee) }
        )
      end

      expect(statements.length).to eq(1)
      expect(statements.first).to start_with('INSERT INTO payments')
    end

    it 'binds every value rather than interpolating any of it' do
      payer = pinecrest
      payee = lopez

      statements = capture_sql do
        described_class.insert(payer_firm_id: payer, batch_id: BATCH,
                               rows: [ row(payee_firm_id: payee, cents: 120_075) ])
      end

      # Five columns, one row: $1 to $5 and nothing else.
      expect(statements.first.scan(/\$\d+/)).to eq(%w[$1 $2 $3 $4 $5])
      expect(statements.first).not_to include('120075')
    end

    it 'grows the placeholder list with the number of payments' do
      payer = pinecrest
      payee = lopez

      statements = capture_sql do
        described_class.insert(payer_firm_id: payer, batch_id: BATCH,
                               rows: Array.new(3) { row(payee_firm_id: payee) })
      end

      expect(statements.first.scan(/\$\d+/).length).to eq(15)
    end

    it 'writes 1,000 payments in one statement' do
      payer = pinecrest
      payee = lopez

      statements = capture_sql do
        described_class.insert(payer_firm_id: payer, batch_id: BATCH,
                               rows: Array.new(1_000) { row(payee_firm_id: payee) })
      end

      expect(statements.length).to eq(1)
      expect(stored.length).to eq(1_000)
    end
  end

  describe 'what each row holds' do
    before do
      described_class.insert(
        payer_firm_id: pinecrest, batch_id: BATCH,
        rows: [ row(payee_firm_id: nair, cents: 625_000, description: 'Overflow returns, August 2026'),
                row(payee_firm_id: lopez, cents: 120_075, description: 'Bookkeeping cleanup, 3 clients') ]
      )
    end

    it 'records the payer on every row' do
      expect(stored.map { |r| r['payer_firm_id'] }).to eq([ pinecrest, pinecrest ])
    end

    it 'records each payee' do
      expect(stored.map { |r| r['payee_firm_id'] }).to eq([ nair, lopez ])
    end

    it 'records each amount as integer cents' do
      expect(stored.map { |r| r['amount_cents'] }).to eq([ 625_000, 120_075 ])
    end

    it 'records each description' do
      expect(stored.map { |r| r['description'] })
        .to eq([ 'Overflow returns, August 2026', 'Bookkeeping cleanup, 3 clients' ])
    end

    it 'preserves the order the request named' do
      expect(stored.first['amount_cents']).to eq(625_000)
    end
  end

  describe 'the batch id (data-model.md payments.batch_id, FR-018c)' do
    it 'is shared by every row of one request' do
      described_class.insert(
        payer_firm_id: pinecrest, batch_id: BATCH,
        rows: [ row(payee_firm_id: nair), row(payee_firm_id: lopez), row(payee_firm_id: nair) ]
      )

      expect(stored.map { |r| r['batch_id' ] }.uniq).to eq([ BATCH ])
    end

    it 'differs between two requests, so a group is exactly one request' do
      other = '11111111-1111-4111-8111-111111111111'
      described_class.insert(payer_firm_id: pinecrest, batch_id: BATCH,
                             rows: [ row(payee_firm_id: nair) ])
      described_class.insert(payer_firm_id: pinecrest, batch_id: other,
                             rows: [ row(payee_firm_id: lopez) ])

      expect(stored.map { |r| r['batch_id'] }).to eq([ BATCH, other ])
    end
  end

  describe 'the description is stored byte-for-byte (FR-002b, US4 scenario 20)' do
    def stored_description(submitted)
      described_class.insert(payer_firm_id: pinecrest, batch_id: BATCH,
                             rows: [ row(payee_firm_id: lopez, description: submitted) ])
      stored.first['description']
    end

    it 'keeps surrounding spaces, which are never trimmed' do
      submitted = '  Bookkeeping cleanup, 3 clients  '

      expect(stored_description(submitted)).to eq(submitted)
    end

    it 'keeps a tab' do
      expect(stored_description("a\tb")).to eq("a\tb")
    end

    it 'keeps newlines, so a multi-line description survives' do
      submitted = "Q3 reconciliation\nInvoices 118-124\nAgreed per call 14 Aug"

      expect(stored_description(submitted)).to eq(submitted)
    end

    it 'keeps a single quote as data rather than ending the statement' do
      # Bind parameters are non-negotiable: a description is caller-controlled
      # free text, including quotes.
      submitted = "O'Brien's cleanup"

      expect(stored_description(submitted)).to eq(submitted)
    end

    it 'keeps an attempted SQL injection as text' do
      submitted = "'); DROP TABLE payments; --"

      expect(stored_description(submitted)).to eq(submitted)
      expect(connection.table_exists?('payments')).to be(true)
    end

    it 'keeps a non-Latin description intact' do
      submitted = [ 0x4E2D, 0x6587, 0x8BF4, 0x660E ].pack('U*')

      expect(stored_description(submitted)).to eq(submitted)
    end

    it 'keeps an astral character intact' do
      submitted = [ 0x1F600 ].pack('U')

      expect(stored_description(submitted)).to eq(submitted)
    end
  end

  describe 'nothing is written when there is nothing to write' do
    it 'issues no statement for an empty row list' do
      # An empty payments list is a 400 long before this point, so this is a
      # guard rather than a reachable case — but an INSERT with no VALUES is a
      # syntax error, which would be a 500.
      payer = pinecrest

      statements = capture_sql do
        described_class.insert(payer_firm_id: payer, batch_id: BATCH, rows: [])
      end

      expect(statements).to be_empty
    end
  end
end
