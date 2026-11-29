require 'rails_helper'

# data-model.md `firms.id`, `firms.name`, `firms.balance_cents`, `firms.uuid`,
# and quickstart.md scenario 5b assertion 4 — the one that fails loudly if the
# unique index was written `UNIQUE (uuid)` instead of on `lower(uuid)`.
#
# Both constraints asserted here are the load-bearing ones data-model.md names:
# remove either and a requirement becomes unenforceable.
RSpec.describe 'the firms table' do
  def connection
    ActiveRecord::Base.connection
  end

  def insert_firm(name:, balance_cents:, uuid:)
    connection.exec_query(
      'INSERT INTO firms (name, balance_cents, uuid) VALUES ($1, $2, $3) RETURNING id',
      'insert firm',
      [ name, balance_cents, uuid ]
    )
  end

  describe 'the public identifier (FR-001a, data-model.md firms.uuid)' do
    it 'refuses two firms whose identifiers differ only in letter case' do
      insert_firm(name: 'Pinecrest CPA Group', balance_cents: 5_000_000,
                  uuid: '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41')

      # A plain UNIQUE (uuid) on a text column would admit this as a second
      # firm sharing one public identity, making a payment's destination
      # ambiguous. The functional index on lower(uuid) forbids it.
      expect {
        insert_firm(name: 'Impostor', balance_cents: 0,
                    uuid: '3F1C9A2E-7B4D-4C1E-9A55-2D8E6F0B7C41')
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'admits two firms whose identifiers differ by more than case' do
      insert_firm(name: 'Pinecrest CPA Group', balance_cents: 5_000_000,
                  uuid: '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41')

      expect {
        insert_firm(name: 'Lopez Bookkeeping', balance_cents: 50_000,
                    uuid: '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10')
      }.not_to raise_error
    end
  end

  describe 'the balance (FR-016, data-model.md firms.balance_cents)' do
    it 'refuses a negative balance by a database constraint' do
      # The one thing that must never happen, true across every instance at
      # once, independent of whether the lock ordering is right.
      expect {
        insert_firm(name: 'Overdrawn', balance_cents: -1,
                    uuid: 'ffffffff-ffff-4fff-8fff-ffffffffffff')
        # Matched on the violation itself, not merely on the column name: a bare
        # /balance_cents/ also matches "relation \"firms\" does not exist", so
        # this example would pass against no table at all.
      }.to raise_error(ActiveRecord::StatementInvalid, /violates check constraint/)
    end

    it 'is 64-bit, not the 32-bit INTEGER docs/challenge.md writes (FR-004a)' do
      column = connection.columns('firms').find { |c| c.name == 'balance_cents' }

      expect(column.sql_type).to eq('bigint')
    end

    it 'holds a value above the 32-bit ceiling' do
      # Asserts the width by storing past it, not only by reading the type name.
      insert_firm(name: 'Very Large Practice', balance_cents: 9_223_372_036_854_775_807,
                  uuid: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')

      stored = connection.select_value(
        "SELECT balance_cents FROM firms WHERE uuid = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'"
      )

      expect(stored).to eq(9_223_372_036_854_775_807)
    end
  end

  describe 'the name (data-model.md firms.name)' do
    it 'is required' do
      expect {
        connection.exec_query(
          'INSERT INTO firms (balance_cents, uuid) VALUES ($1, $2)',
          'insert nameless firm',
          [ 0, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb' ]
        )
      }.to raise_error(ActiveRecord::NotNullViolation)
    end
  end
end
