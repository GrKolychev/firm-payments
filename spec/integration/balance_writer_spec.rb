require 'rails_helper'

# research.md section 8 statements 4 and 5, data-model.md `firms.balance_cents`,
# Principle IV.
#
# The arithmetic is done by the database on the stored column rather than by
# reading a balance into Ruby and writing a computed total back. That matters
# under the lock: `balance_cents - $1` cannot be stale, whereas a read-modify-
# write could be.
RSpec.describe BalanceWriter do
  let(:connection) { ActiveRecord::Base.connection }

  def firm_id(uuid)
    connection.select_value('SELECT id FROM firms WHERE uuid = $1', 'find firm',
                            [ ActiveRecord::Relation::QueryAttribute.new(
                              'uuid', uuid, ActiveRecord::Type::String.new
                            ) ])
  end

  def balance_of(id)
    connection.select_value('SELECT balance_cents FROM firms WHERE id = $1', 'read balance',
                            [ ActiveRecord::Relation::QueryAttribute.new(
                              'id', id, ActiveRecord::Type::BigInteger.new
                            ) ])
  end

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

  before { load Rails.root.join('db/seeds.rb').to_s }

  let(:pinecrest) { firm_id('3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41') }
  let(:lopez) { firm_id('8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10') }

  describe 'the debit' do
    it 'moves exactly the cents given' do
      described_class.debit(firm_id: pinecrest, cents: 1_325_125)

      expect(balance_of(pinecrest)).to eq(5_000_000 - 1_325_125)
    end

    it 'leaves the balance an Integer' do
      described_class.debit(firm_id: pinecrest, cents: 1)

      expect(balance_of(pinecrest)).to be_an(Integer)
    end

    it 'can take a balance to exactly zero' do
      described_class.debit(firm_id: pinecrest, cents: 5_000_000)

      expect(balance_of(pinecrest)).to eq(0)
    end

    it 'is refused by the database constraint if it would overdraw (FR-016)' do
      # Defence in depth behind the lock. If this ever fires in production a bug
      # exists, and the request becomes an error rather than a silent overdraft.
      expect { described_class.debit(firm_id: pinecrest, cents: 5_000_001) }
        .to raise_error(ActiveRecord::StatementInvalid, /violates check constraint/)
    end

    it 'touches only the firm named' do
      described_class.debit(firm_id: pinecrest, cents: 1_000)

      expect(balance_of(lopez)).to eq(50_000)
    end

    it 'uses the handwritten statement of research.md section 8' do
      id = pinecrest # resolved before capturing, so its lookup is not captured
      statements = capture_sql { described_class.debit(firm_id: id, cents: 1) }

      expect(statements)
        .to eq([ 'UPDATE firms SET balance_cents = balance_cents - $1 WHERE id = $2' ])
    end

    it 'binds both values rather than interpolating them' do
      id = pinecrest
      statements = capture_sql { described_class.debit(firm_id: id, cents: 1) }

      expect(statements.first.scan(/\$\d+/)).to eq([ '$1', '$2' ])
      expect(statements.first).not_to include('5000000')
    end
  end

  describe 'the credit' do
    it 'moves exactly the cents given' do
      described_class.credit(firm_id: lopez, cents: 120_075)

      expect(balance_of(lopez)).to eq(50_000 + 120_075)
    end

    it 'uses the handwritten statement of research.md section 8' do
      id = lopez
      statements = capture_sql { described_class.credit(firm_id: id, cents: 1) }

      expect(statements)
        .to eq([ 'UPDATE firms SET balance_cents = balance_cents + $1 WHERE id = $2' ])
    end

    it 'binds both values rather than interpolating them' do
      id = lopez
      statements = capture_sql { described_class.credit(firm_id: id, cents: 1) }

      expect(statements.first.scan(/\$\d+/)).to eq([ '$1', '$2' ])
    end

    it 'carries a value above the 32-bit ceiling intact (FR-004a)' do
      described_class.credit(firm_id: lopez, cents: 3_000_000_000)

      expect(balance_of(lopez)).to eq(50_000 + 3_000_000_000)
    end
  end

  describe 'the two together conserve money (FR-017)' do
    it 'leaves the total across both firms unchanged' do
      before_total = balance_of(pinecrest) + balance_of(lopez)

      described_class.debit(firm_id: pinecrest, cents: 120_075)
      described_class.credit(firm_id: lopez, cents: 120_075)

      expect(balance_of(pinecrest) + balance_of(lopez)).to eq(before_total)
    end

    it 'conserves money for an amount with no exact binary representation' do
      # 1200.75 dollars. If a Float were anywhere on this path the two sides
      # would not cancel exactly.
      cents = Amount.parse('1200.75').cents
      before_total = balance_of(pinecrest) + balance_of(lopez)

      described_class.debit(firm_id: pinecrest, cents: cents)
      described_class.credit(firm_id: lopez, cents: cents)

      expect(balance_of(pinecrest) + balance_of(lopez)).to eq(before_total)
    end
  end

  describe 'no float on the money path (Principle IV)' do
    it 'has no Float, BigDecimal or rounding anywhere in the file' do
      code = File.readlines(Rails.root.join('app/persistence/balance_writer.rb'))
        .reject { |line| line.strip.start_with?('#') }
        .join

      expect(code).not_to match(/\bto_f\b|\bFloat\b|\bBigDecimal\b|\bround\b|\bceil\b|\bfloor\b/)
    end

    it 'refuses a non-integer amount rather than silently truncating it' do
      expect { described_class.debit(firm_id: pinecrest, cents: 120_07.5) }
        .to raise_error(ArgumentError)
    end
  end
end
