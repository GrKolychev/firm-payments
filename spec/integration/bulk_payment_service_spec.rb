require 'rails_helper'

# Principle V, research.md section 8, FR-016a, FR-016b, FR-017, FR-018d,
# US1 scenario 3.
#
# The transaction boundary. This is the only place ActiveRecord::Base.transaction
# appears in the application, which the last example in this file asserts by
# scanning the real files.
RSpec.describe BulkPaymentService do
  PINECREST_UUID = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  LOPEZ_UUID = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  NAIR_UUID = 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25'

  let(:connection) { ActiveRecord::Base.connection }

  before { load Rails.root.join('db/seeds.rb').to_s }

  def firm(uuid)
    connection.exec_query(
      'SELECT id, balance_cents FROM firms WHERE lower(uuid) = $1', 'find firm',
      [ ActiveRecord::Relation::QueryAttribute.new('u', uuid.downcase, ActiveRecord::Type::String.new) ]
    ).first
  end

  def balance(uuid) = firm(uuid)['balance_cents']

  def payments_rows = connection.exec_query('SELECT * FROM payments ORDER BY id').to_a

  def validated(payer: PINECREST_UUID, payments: [])
    entries = payments.map do |(payee, cents, description)|
      ContractValidator::Payment.new(cents, payee, description || 'Referral fee')
    end
    ContractValidator::Validated.new(payer, entries)
  end

  def call(**kwargs) = described_class.call(validated(**kwargs), correlation_id: 'service-spec')

  def capture_sql
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      statements << { sql: payload[:sql], name: payload[:name] }
    end
    yield
    statements
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'the challenge sample' do
    def apply_sample
      call(payments: [ [ NAIR_UUID, 625_000, 'Overflow returns, August 2026' ],
                       [ NAIR_UUID, 580_050, 'Amended returns, August 2026' ],
                       [ LOPEZ_UUID, 120_075, 'Bookkeeping cleanup, 3 clients' ] ])
    end

    it 'is applied' do
      expect(apply_sample.status).to eq(:applied)
    end

    it 'debits the payer by the total to the cent' do
      apply_sample

      expect(balance(PINECREST_UUID)).to eq(3_674_875)
    end

    it 'credits Lopez to the cent' do
      apply_sample

      expect(balance(LOPEZ_UUID)).to eq(170_075)
    end

    it 'credits Nair the sum of both its payments, to the cent' do
      apply_sample

      expect(balance(NAIR_UUID)).to eq(1_405_050)
    end

    it 'writes three payment rows' do
      apply_sample

      expect(payments_rows.length).to eq(3)
    end
  end

  describe 'one request is one transaction' do
    it 'opens exactly one transaction' do
      statements = capture_sql do
        call(payments: [ [ LOPEZ_UUID, 1_000, nil ] ])
      end

      begins = statements.count { |s| s[:sql].match?(/\A(BEGIN|SAVEPOINT)/i) }
      expect(begins).to eq(1)
    end

    it 'makes the ordered lock the first statement of that transaction' do
      statements = capture_sql do
        call(payments: [ [ LOPEZ_UUID, 1_000, nil ], [ NAIR_UUID, 2_000, nil ] ])
      end

      first_real = statements.reject { |s|
        s[:name] == 'TRANSACTION' || s[:sql].match?(/\A(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)
      }.first

      expect(first_real[:sql]).to eq(FirmLocker::SQL)
    end

    it 'leaves nothing behind when a denial happens after the lock' do
      call(payments: [ [ LOPEZ_UUID, 5_000_001, nil ] ])

      expect(payments_rows).to be_empty
      expect(balance(PINECREST_UUID)).to eq(5_000_000)
    end
  end

  describe 'a payee named twice (US1 scenario 3, FR-016b)' do
    def apply_twice(second_spelling)
      call(payments: [ [ LOPEZ_UUID, 100_000, 'first' ], [ second_spelling, 20_075, 'second' ] ])
    end

    it 'credits that payee once, with the sum' do
      apply_twice(LOPEZ_UUID)

      expect(balance(LOPEZ_UUID)).to eq(50_000 + 120_075)
    end

    it 'issues exactly one credit UPDATE for it' do
      statements = capture_sql { apply_twice(LOPEZ_UUID) }

      credits = statements.count { |s| s[:sql] == BalanceWriter::CREDIT_SQL }
      expect(credits).to eq(1)
    end

    it 'still writes two separate payment rows' do
      apply_twice(LOPEZ_UUID)

      expect(payments_rows.length).to eq(2)
      expect(payments_rows.map { |r| r['amount_cents'] }).to eq([ 100_000, 20_075 ])
    end

    it 'treats two spellings differing only in case as one payee (FR-001a)' do
      apply_twice(LOPEZ_UUID.upcase)

      expect(balance(LOPEZ_UUID)).to eq(50_000 + 120_075)
    end

    it 'issues one credit UPDATE for two spellings differing only in case' do
      statements = capture_sql { apply_twice(LOPEZ_UUID.upcase) }

      expect(statements.count { |s| s[:sql] == BalanceWriter::CREDIT_SQL }).to eq(1)
    end

    it 'locks that payee row once, not twice' do
      statements = capture_sql { apply_twice(LOPEZ_UUID.upcase) }

      expect(statements.count { |s| s[:sql] == FirmLocker::SQL }).to eq(1)
    end
  end

  describe 'the batch id (FR-018d)' do
    it 'is generated by the service' do
      outcome = call(payments: [ [ LOPEZ_UUID, 1_000, nil ] ])

      expect(outcome.batch_id).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
    end

    it 'is shared by every row of the request' do
      outcome = call(payments: [ [ LOPEZ_UUID, 1_000, nil ], [ NAIR_UUID, 2_000, nil ] ])

      expect(payments_rows.map { |r| r['batch_id'] }.uniq).to eq([ outcome.batch_id ])
    end

    it 'differs between two requests, so a group is exactly one request' do
      first = call(payments: [ [ LOPEZ_UUID, 1_000, nil ] ])
      second = call(payments: [ [ LOPEZ_UUID, 1_000, nil ] ])

      expect(first.batch_id).not_to eq(second.batch_id)
    end

    it 'is never derived from anything the caller sent' do
      # A caller must not be able to set, influence or collide a batch_id,
      # because FR-018c's guarantee - one batch_id identifies exactly one
      # request - cannot hold for a value a caller controls.
      hostile = '11111111-1111-4111-8111-111111111111'
      outcome = call(payments: [ [ LOPEZ_UUID, 1_000, hostile ] ])

      expect(outcome.batch_id).not_to eq(hostile)
    end
  end

  describe 'money is conserved (FR-017)' do
    def total_held
      connection.select_value('SELECT SUM(balance_cents) FROM firms')
    end

    it 'leaves the total held by all firms unchanged' do
      before_total = total_held

      call(payments: [ [ NAIR_UUID, 625_000, nil ], [ LOPEZ_UUID, 120_075, nil ] ])

      expect(total_held).to eq(before_total)
    end

    it 'debits exactly what it credits, for a repeated payee' do
      before_total = total_held

      call(payments: [ [ LOPEZ_UUID, 100_000, nil ], [ LOPEZ_UUID, 20_075, nil ] ])

      expect(total_held).to eq(before_total)
    end

    it 'conserves money for amounts with no exact binary representation' do
      before_total = total_held
      cents = [ Amount.parse('1200.75').cents, Amount.parse('0.10').cents ]

      call(payments: [ [ LOPEZ_UUID, cents.first, nil ], [ NAIR_UUID, cents.last, nil ] ])

      expect(total_held).to eq(before_total)
    end

    it 'records payment rows summing to the amount debited' do
      call(payments: [ [ NAIR_UUID, 625_000, nil ], [ LOPEZ_UUID, 120_075, nil ] ])

      debited = 5_000_000 - balance(PINECREST_UUID)
      expect(payments_rows.sum { |r| r['amount_cents'] }).to eq(debited)
    end
  end

  describe 'stage 5, the rules that need the locked rows' do
    it 'denies an unknown payee without saying which rule applied' do
      outcome = call(payments: [ [ 'ffffffff-ffff-4fff-8fff-ffffffffffff', 1_000, nil ] ])

      expect(outcome.status).to eq(:denied)
      expect(outcome.reason).to eq(:unknown_firm)
    end

    it 'denies an unknown payer' do
      outcome = call(payer: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
                     payments: [ [ LOPEZ_UUID, 1_000, nil ] ])

      expect(outcome.reason).to eq(:unknown_firm)
    end

    it 'denies the whole request when one payee of several is unknown' do
      outcome = call(payments: [ [ LOPEZ_UUID, 1_000, nil ],
                                 [ 'ffffffff-ffff-4fff-8fff-ffffffffffff', 1_000, nil ] ])

      expect(outcome.reason).to eq(:unknown_firm)
      expect(balance(LOPEZ_UUID)).to eq(50_000)
    end

    it 'applies a request that spends the balance exactly' do
      outcome = call(payments: [ [ LOPEZ_UUID, 5_000_000, nil ] ])

      expect(outcome.status).to eq(:applied)
      expect(balance(PINECREST_UUID)).to eq(0)
    end

    it 'denies a request one cent over the balance' do
      outcome = call(payments: [ [ LOPEZ_UUID, 5_000_001, nil ] ])

      expect(outcome.reason).to eq(:insufficient_funds)
    end

    it 'compares the total of the request, not each payment' do
      # Each payment is affordable alone; together they are not.
      outcome = call(payments: [ [ LOPEZ_UUID, 3_000_000, nil ], [ NAIR_UUID, 3_000_000, nil ] ])

      expect(outcome.reason).to eq(:insufficient_funds)
    end

    it 'denies a credit that would take a payee above the storage ceiling (FR-013a)' do
      # Checked in Ruby against the value read under the lock, before the UPDATE
      # is issued, so the ceiling is never reached and no database error occurs
      # on the money path.
      connection.exec_query(
        'UPDATE firms SET balance_cents = $1 WHERE lower(uuid) = $2', 'raise balance',
        [ ActiveRecord::Relation::QueryAttribute.new('b', 9_223_372_036_854_775_807,
                                                     ActiveRecord::Type::BigInteger.new),
          ActiveRecord::Relation::QueryAttribute.new('u', LOPEZ_UUID,
                                                     ActiveRecord::Type::String.new) ]
      )

      outcome = call(payments: [ [ LOPEZ_UUID, 1_000, nil ] ])

      expect(outcome.reason).to eq(:payee_ceiling)
    end

    it 'leaves nothing written for any stage 5 denial' do
      call(payments: [ [ LOPEZ_UUID, 5_000_001, nil ] ])

      expect(payments_rows).to be_empty
      expect(balance(PINECREST_UUID)).to eq(5_000_000)
      expect(balance(LOPEZ_UUID)).to eq(50_000)
    end
  end

  describe 'Principle V' do
    it 'is the only place a transaction is opened' do
      # Asserted against the real files. A second transaction boundary anywhere
      # would make "one request, one transaction" unenforceable by review.
      offenders = Dir[Rails.root.join('app/**/*.rb')]
        .reject { |path| path.end_with?('services/bulk_payment_service.rb') }
        .select { |path| File.read(path).match?(/\.transaction\b/) }

      expect(offenders).to be_empty,
        "a transaction is opened outside the service in: #{offenders.inspect}"
    end
  end
end
