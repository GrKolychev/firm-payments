require 'rails_helper'

# FR-016a, FR-016b, FR-001a, research.md sections 6 and 8.
#
# Part of execution obligation 4. The whole deadlock-freedom argument rests on
# this one statement, so the statement itself is asserted verbatim: a query
# builder's output could change with a gem upgrade, and the correctness argument
# would change with it silently.
#
# That PostgreSQL actually acquires the locks in ORDER BY order is a separate
# claim, and reasoning is not accepted for it — the evidence is the Phase 5
# concurrency suite.
RSpec.describe FirmLocker do
  PINECREST = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  LOPEZ = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  NAIR = 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25'

  EXPECTED_SQL =
    'SELECT id, uuid, balance_cents FROM firms ' \
    'WHERE lower(uuid) = ANY($1) ORDER BY id FOR UPDATE'

  before do
    load Rails.root.join('db/seeds.rb').to_s
  end

  # Statements in the order the adapter issued them, with transaction control
  # (BEGIN / SAVEPOINT / RELEASE / COMMIT) filtered out.
  def capture_sql
    statements = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      statements << payload[:sql] unless payload[:name] == 'TRANSACTION' ||
                                         payload[:sql].match?(/\A(BEGIN|COMMIT|ROLLBACK|SAVEPOINT|RELEASE)/i)
    end
    yield
    statements
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  describe 'the statement itself' do
    it 'is the single ordered SELECT ... FOR UPDATE research.md section 8 names' do
      statements = capture_sql { described_class.lock([ PINECREST ]) }

      expect(statements).to eq([ EXPECTED_SQL ])
    end

    it 'issues exactly one statement, so no unlocked read precedes it' do
      # The payer's balance is read from this locked set, never by an earlier
      # read that a concurrent request could invalidate.
      statements = capture_sql { described_class.lock([ PINECREST, LOPEZ, NAIR ]) }

      expect(statements.length).to eq(1)
    end

    it 'locks by lower(uuid), not by uuid' do
      # A plain `WHERE uuid = ANY($1)` would miss the functional index and, far
      # worse, would fail to find a firm whose caller spelled it in upper case.
      statements = capture_sql { described_class.lock([ PINECREST ]) }

      expect(statements.first).to include('lower(uuid) = ANY($1)')
    end

    it 'orders by id, which is the global lock order of FR-016a' do
      statements = capture_sql { described_class.lock([ PINECREST ]) }

      expect(statements.first).to match(/ORDER BY id FOR UPDATE\z/)
    end

    it 'is the first statement of the transaction' do
      statements = capture_sql do
        ActiveRecord::Base.transaction do
          described_class.lock([ PINECREST, LOPEZ ])
          ActiveRecord::Base.connection.select_value('SELECT 1')
        end
      end

      expect(statements.first).to eq(EXPECTED_SQL)
    end
  end

  describe 'what it returns' do
    it 'returns the id, uuid and balance of each firm named' do
      rows = described_class.lock([ PINECREST ])

      expect(rows.length).to eq(1)
      expect(rows.first['uuid']).to eq(PINECREST)
      expect(rows.first['balance_cents']).to eq(5_000_000)
      expect(rows.first['id']).to be_a(Integer)
    end

    it 'returns the stored spelling of the identifier, not the folded one' do
      rows = described_class.lock([ PINECREST.upcase ])

      expect(rows.first['uuid']).to eq(PINECREST)
    end

    it 'returns every firm named, ordered by id' do
      rows = described_class.lock([ NAIR, PINECREST, LOPEZ ])

      expect(rows.map { |row| row['id'] }).to eq(rows.map { |row| row['id'] }.sort)
    end

    it 'returns fewer rows than identifiers when a firm does not exist' do
      # Which is how the service detects an unknown firm, in stage 5.
      rows = described_class.lock([ PINECREST, 'ffffffff-ffff-4fff-8fff-ffffffffffff' ])

      expect(rows.length).to eq(1)
    end

    it 'returns no rows for an identifier that is not a UUID at all' do
      # research.md section 6: with a TEXT column an unparseable identifier is
      # simply a value matching no row, rather than a PG::InvalidTextRepresentation
      # on the money path.
      expect { described_class.lock([ 'not-a-uuid-at-all' ]) }.not_to raise_error
      expect(described_class.lock([ 'not-a-uuid-at-all' ])).to be_empty
    end

    it 'passes a quote in an identifier as data, not as SQL' do
      hostile = "' OR 1=1 --"

      expect(described_class.lock([ hostile ])).to be_empty
    end
  end

  describe 'an upper-cased identifier reaches the firm it names (FR-001a)' do
    it 'finds the payer when the caller sent upper case' do
      # Without the folding a firm that exists is reported unknown, and because
      # FR-011 makes every denial silent the caller could never find out why.
      rows = described_class.lock([ PINECREST.upcase ])

      expect(rows.length).to eq(1)
    end

    it 'finds a firm from a mixed-case spelling' do
      mixed = PINECREST.chars.each_with_index.map { |c, i| i.even? ? c.upcase : c }.join

      expect(described_class.lock([ mixed ]).length).to eq(1)
    end
  end

  describe 'the lock set is the distinct folded set of payer plus payees (FR-016b)' do
    def lock_set(payer, payees) = described_class.lock_set(payer, payees)

    it 'is the payer plus every distinct payee' do
      expect(lock_set(PINECREST, [ LOPEZ, NAIR ]))
        .to contain_exactly(PINECREST, LOPEZ, NAIR)
    end

    it 'folds every identifier to lower case before binding' do
      expect(lock_set(PINECREST.upcase, [ LOPEZ.upcase ]))
        .to contain_exactly(PINECREST, LOPEZ)
    end

    it 'counts a payee named twice in the same case once' do
      expect(lock_set(PINECREST, [ LOPEZ, LOPEZ ])).to contain_exactly(PINECREST, LOPEZ)
    end

    it 'counts a payee named twice in different cases once' do
      # Otherwise one firm would contribute two rows to the lock set, and the
      # distinctness FR-016b requires would be lost.
      expect(lock_set(PINECREST, [ LOPEZ, LOPEZ.upcase ]))
        .to contain_exactly(PINECREST, LOPEZ)
    end

    it 'binds the set as one array parameter' do
      statements = capture_sql { described_class.lock(lock_set(PINECREST, [ LOPEZ, NAIR ])) }

      # One placeholder regardless of how many firms are named, which is what
      # keeps the statement itself constant and reviewable.
      expect(statements.first.scan(/\$\d+/)).to eq([ '$1' ])
    end
  end
end
