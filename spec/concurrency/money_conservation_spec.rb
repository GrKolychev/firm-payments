require 'rails_helper'

# US3 scenarios 2 and 3, SC-003, FR-017, FR-016.
#
# Many concurrent requests against one payer. The point is not that some are
# denied — that is US3 scenario 1 — but that whatever the interleaving, the
# books balance: nothing is created, nothing vanishes, and the payer's balance
# falls by exactly the total of the requests that were accepted and no more.
RSpec.describe 'many concurrent requests against one payer', :concurrency do
  PAYER = '11111111-1111-4111-8111-111111111111'
  PAYEES = [
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    'dddddddd-dddd-4ddd-8ddd-dddddddddddd'
  ].freeze

  CONCURRENT = 12
  PAYMENT_CENTS = 10_000
  ROUNDS = 8

  # Room for 7 of the 12 requests. The contention is the point: enough accepted
  # for the arithmetic to be non-trivial, enough denied for the denial path to
  # run under contention too.
  STARTING_BALANCE = 70_000

  def seed_everything
    ActiveRecord::Base.connection.truncate_tables('payments', 'firms')
    seed_firm(uuid: PAYER, balance_cents: STARTING_BALANCE, name: 'Payer')
    PAYEES.each_with_index { |uuid, i| seed_firm(uuid: uuid, balance_cents: 0, name: "Payee #{i}") }
  end

  def round
    seed_everything

    bodies = Array.new(CONCURRENT) do |i|
      request_body(payer_firm_uuid: PAYER, payments: [ [ PAYEES[i % PAYEES.length], '100' ] ])
    end

    statuses = fire_together(bodies)

    {
      statuses: statuses,
      accepted: statuses.count(201),
      denied: statuses.count(422),
      balances: balances,
      total: total_held,
      payments: payment_count,
      written: ActiveRecord::Base.connection
        .select_value('SELECT COALESCE(SUM(amount_cents), 0) FROM payments')
    }
  end

  let(:rounds) { Array.new(ROUNDS) { round } }

  it 'answers every request with a status, never an exception' do
    expect(rounds.flat_map { |r| r[:statuses] }.reject { |s| s.is_a?(Integer) }).to be_empty
  end

  it 'answers every request either 201 or 422' do
    expect(rounds.flat_map { |r| r[:statuses] }.uniq.sort).to eq([ 201, 422 ])
  end

  it 'conserves the total held by all firms (FR-017, SC-003)' do
    expect(rounds.map { |r| r[:total] }.uniq).to eq([ STARTING_BALANCE ])
  end

  it 'debits the payer by exactly the total of the accepted requests only' do
    rounds.each do |r|
      expect(r[:balances][PAYER]).to eq(STARTING_BALANCE - (r[:accepted] * PAYMENT_CENTS))
    end
  end

  it 'never leaves any balance negative (FR-016)' do
    expect(rounds.flat_map { |r| r[:balances].values }.min).to be >= 0
  end

  it 'writes exactly one payment row per accepted request' do
    rounds.each { |r| expect(r[:payments]).to eq(r[:accepted]) }
  end

  it 'accepts exactly as many as the balance allows, no more and no fewer' do
    # The sharp form: with room for 7 and 12 requests in flight, the count is
    # determined — not merely bounded. Fewer would mean money stranded, more
    # would mean an overdraft.
    expect(rounds.map { |r| r[:accepted] }.uniq).to eq([ STARTING_BALANCE / PAYMENT_CENTS ])
  end

  it 'credits the payees a total equal to what the payer lost' do
    rounds.each do |r|
      credited = r[:balances].reject { |uuid, _| uuid == PAYER }.values.sum
      expect(credited).to eq(STARTING_BALANCE - r[:balances][PAYER])
    end
  end

  it 'records payment rows summing to exactly what was debited' do
    # Read inside each round, not afterwards: every round truncates, so a query
    # run at the end would only ever see the last round and the example would
    # silently stop checking the other seven.
    rounds.each do |r|
      expect(r[:written]).to eq(STARTING_BALANCE - r[:balances][PAYER])
    end
  end
end
