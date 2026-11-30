require 'rails_helper'

# US3 scenario 1, SC-005, FR-016a. Part of execution obligation 2.
#
# A payer that can afford either of two concurrent requests but not both. The
# only acceptable outcomes are one 201 and one 422: two 201s is an overdraft and
# two 422s loses money the payer had.
#
# Each example runs many iterations, because a lock bug is a race and a single
# pass is not evidence of anything.
RSpec.describe 'two concurrent requests against one payer', :concurrency do
  PAYER = '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41'
  PAYEE_A = '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10'
  PAYEE_B = 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25'

  ITERATIONS = 25

  # The payer holds exactly one request's worth.
  def seed_all
    seed_firm(uuid: PAYER, balance_cents: 100_000, name: 'Pinecrest CPA Group')
    seed_firm(uuid: PAYEE_A, balance_cents: 0, name: 'Lopez Bookkeeping')
    seed_firm(uuid: PAYEE_B, balance_cents: 0, name: 'Nair Tax Services')
  end

  def truncate_all
    ActiveRecord::Base.connection.truncate_tables('payments', 'firms')
  end

  # Runs one round and yields the statuses plus the resulting state.
  def round
    truncate_all
    seed_all

    bodies = [
      request_body(payer_firm_uuid: PAYER, payments: [ [ PAYEE_A, '1000' ] ]),
      request_body(payer_firm_uuid: PAYER, payments: [ [ PAYEE_B, '1000' ] ])
    ]

    statuses = fire_together(bodies)

    { statuses: statuses, balances: balances, total: total_held, payments: payment_count }
  end

  it 'answers exactly one 201 and one 422, every time' do
    outcomes = Array.new(ITERATIONS) { round[:statuses].sort }

    expect(outcomes.uniq).to eq([ [ 201, 422 ] ])
  end

  it 'never leaves the payer with a negative balance (SC-005)' do
    balances_seen = Array.new(ITERATIONS) { round[:balances][PAYER] }

    expect(balances_seen.min).to be >= 0
  end

  it 'leaves the payer at exactly zero, the one accepted request having spent it' do
    balances_seen = Array.new(ITERATIONS) { round[:balances][PAYER] }

    expect(balances_seen.uniq).to eq([ 0 ])
  end

  it 'credits exactly one payee' do
    credited = Array.new(ITERATIONS) do
      state = round
      [ state[:balances][PAYEE_A], state[:balances][PAYEE_B] ].sort
    end

    expect(credited.uniq).to eq([ [ 0, 100_000 ] ])
  end

  it 'writes exactly one payment row' do
    counts = Array.new(ITERATIONS) { round[:payments] }

    expect(counts.uniq).to eq([ 1 ])
  end

  it 'conserves money across every round (FR-017)' do
    totals = Array.new(ITERATIONS) { round[:total] }

    expect(totals.uniq).to eq([ 100_000 ])
  end

  it 'never lets a database error reach a caller' do
    # fire_together returns an exception class name instead of a status if one
    # escaped the application, so a deadlock or a lock timeout would appear here
    # rather than being swallowed.
    statuses = Array.new(ITERATIONS).flat_map { round[:statuses] }

    expect(statuses.map(&:class).uniq).to eq([ Integer ])
    expect(statuses.uniq.sort).to eq([ 201, 422 ])
  end
end
