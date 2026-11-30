require 'rails_helper'

# US3 scenarios 5 and 6, FR-016c. **The central evidence for execution
# obligation 2 of plan.md.**
#
# Two firms paying each other at the same time is the interleaving a payer-first
# lock order would deadlock on by construction: A would hold A and want B while
# B holds B and wants A. FR-016a's answer is that the lock is one statement
# ordered by `id`, so both requests acquire the two rows in the same sequence
# and no cycle can form.
#
# That argument is not accepted here. FR-016c forbids arguing it from the
# design, and this file is the execution that replaces the argument.
RSpec.describe 'two firms paying each other at once', :concurrency do
  # Deliberately seeded so that A sorts before B by id — A is inserted first —
  # while the requests name them in opposite directions.
  FIRM_A = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
  FIRM_B = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'

  ROUNDS = 25

  def truncate_all
    ActiveRecord::Base.connection.truncate_tables('payments', 'firms')
  end

  def seed(a_cents:, b_cents:)
    truncate_all
    seed_firm(uuid: FIRM_A, balance_cents: a_cents, name: 'Firm A')
    seed_firm(uuid: FIRM_B, balance_cents: b_cents, name: 'Firm B')
  end

  def mutual_bodies(a_pays:, b_pays:)
    [
      request_body(payer_firm_uuid: FIRM_A, payments: [ [ FIRM_B, a_pays ] ]),
      request_body(payer_firm_uuid: FIRM_B, payments: [ [ FIRM_A, b_pays ] ])
    ]
  end

  describe 'both payers funded (US3 scenario 5)' do
    def round
      seed(a_cents: 100_000, b_cents: 100_000)
      statuses = fire_together(mutual_bodies(a_pays: '300', b_pays: '500'))

      { statuses: statuses, balances: balances, total: total_held, payments: payment_count }
    end

    it 'answers both requests 201' do
      outcomes = Array.new(ROUNDS) { round[:statuses].sort }

      expect(outcomes.uniq).to eq([ [ 201, 201 ] ])
    end

    it 'never lets a deadlock error reach a caller (FR-016c)' do
      # A deadlock surfaces as a String here rather than an Integer status, so
      # a single occurrence in any round fails this.
      statuses = Array.new(ROUNDS).flat_map { round[:statuses] }

      expect(statuses.reject { |s| s.is_a?(Integer) }).to be_empty
    end

    it 'leaves each balance at start minus paid plus received' do
      states = Array.new(ROUNDS) { round[:balances] }

      # A paid 30,000 and received 50,000; B paid 50,000 and received 30,000.
      expected = { FIRM_A => 100_000 - 30_000 + 50_000,
                   FIRM_B => 100_000 - 50_000 + 30_000 }
      expect(states.uniq).to eq([ expected ])
    end

    it 'writes both payment rows' do
      expect(Array.new(ROUNDS) { round[:payments] }.uniq).to eq([ 2 ])
    end

    it 'conserves money every round' do
      expect(Array.new(ROUNDS) { round[:total] }.uniq).to eq([ 200_000 ])
    end
  end

  describe 'only one payer funded (US3 scenario 6)' do
    def round
      # B cannot afford its payment; A can afford its own.
      seed(a_cents: 100_000, b_cents: 100)
      statuses = fire_together(mutual_bodies(a_pays: '300', b_pays: '500'))

      { statuses: statuses, balances: balances, total: total_held, payments: payment_count }
    end

    it 'answers one 201 and one 422' do
      outcomes = Array.new(ROUNDS) { round[:statuses].sort }

      expect(outcomes.uniq).to eq([ [ 201, 422 ] ])
    end

    it 'never lets a deadlock error reach a caller' do
      statuses = Array.new(ROUNDS).flat_map { round[:statuses] }

      expect(statuses.reject { |s| s.is_a?(Integer) }).to be_empty
    end

    it 'applies only the affordable request' do
      states = Array.new(ROUNDS) { round[:balances] }

      # A's 30,000 to B succeeds; B's 50,000 to A is denied, so B keeps its 100.
      expected = { FIRM_A => 100_000 - 30_000,
                   FIRM_B => 100 + 30_000 }
      expect(states.uniq).to eq([ expected ])
    end

    it 'writes exactly one payment row' do
      expect(Array.new(ROUNDS) { round[:payments] }.uniq).to eq([ 1 ])
    end

    it 'never leaves a negative balance' do
      seen = Array.new(ROUNDS) { round[:balances].values.min }

      expect(seen.min).to be >= 0
    end

    it 'conserves money every round' do
      expect(Array.new(ROUNDS) { round[:total] }.uniq).to eq([ 100_100 ])
    end
  end

  describe 'the requests really do name the firms in opposite orders' do
    it 'has A sorting before B by id, so the two requests are genuinely opposed' do
      # Without this the example above could be two requests that happen to
      # agree on an order, and the deadlock it exists to rule out would never
      # have been possible.
      seed(a_cents: 1, b_cents: 1)
      rows = ActiveRecord::Base.connection
        .exec_query('SELECT uuid FROM firms ORDER BY id').to_a.map { |r| r['uuid'] }

      expect(rows).to eq([ FIRM_A, FIRM_B ])
    end
  end
end
