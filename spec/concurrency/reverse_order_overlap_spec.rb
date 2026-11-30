require 'rails_helper'

# US3 scenario 4, FR-016a, FR-016b.
#
# Two payers whose payee lists overlap and are named in opposite orders. The
# request order is the obvious thing a naive implementation would lock in, and
# it is exactly what would deadlock here. The lock is ordered by `id`, so the
# order a caller wrote its payments in does not reach the database at all.
RSpec.describe 'two payers with payee lists in opposite orders', :concurrency do
  PAYER_ONE = '11111111-1111-4111-8111-111111111111'
  PAYER_TWO = '22222222-2222-4222-8222-222222222222'
  PAYEE_X = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
  PAYEE_Y = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
  PAYEE_Z = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'

  ROUNDS = 20

  def seed_everything
    ActiveRecord::Base.connection.truncate_tables('payments', 'firms')
    seed_firm(uuid: PAYER_ONE, balance_cents: 1_000_000, name: 'Payer One')
    seed_firm(uuid: PAYER_TWO, balance_cents: 1_000_000, name: 'Payer Two')
    seed_firm(uuid: PAYEE_X, balance_cents: 0, name: 'Payee X')
    seed_firm(uuid: PAYEE_Y, balance_cents: 0, name: 'Payee Y')
    seed_firm(uuid: PAYEE_Z, balance_cents: 0, name: 'Payee Z')
  end

  def round
    seed_everything

    statuses = fire_together([
      # Ascending by the order the payees were created.
      request_body(payer_firm_uuid: PAYER_ONE,
                   payments: [ [ PAYEE_X, '100' ], [ PAYEE_Y, '200' ], [ PAYEE_Z, '300' ] ]),
      # The exact reverse.
      request_body(payer_firm_uuid: PAYER_TWO,
                   payments: [ [ PAYEE_Z, '300' ], [ PAYEE_Y, '200' ], [ PAYEE_X, '100' ] ])
    ])

    { statuses: statuses, balances: balances, total: total_held, payments: payment_count }
  end

  it 'answers both requests' do
    outcomes = Array.new(ROUNDS) { round[:statuses].sort }

    expect(outcomes.uniq).to eq([ [ 201, 201 ] ])
  end

  it 'never lets a deadlock reach either caller' do
    statuses = Array.new(ROUNDS).flat_map { round[:statuses] }

    expect(statuses.reject { |s| s.is_a?(Integer) }).to be_empty
  end

  it 'leaves each payee holding the sum of its credits from both requests' do
    states = Array.new(ROUNDS) { round[:balances] }

    expected = {
      PAYER_ONE => 1_000_000 - 60_000,
      PAYER_TWO => 1_000_000 - 60_000,
      PAYEE_X => 10_000 * 2,
      PAYEE_Y => 20_000 * 2,
      PAYEE_Z => 30_000 * 2
    }
    expect(states.uniq).to eq([ expected ])
  end

  it 'writes all six payment rows' do
    expect(Array.new(ROUNDS) { round[:payments] }.uniq).to eq([ 6 ])
  end

  it 'conserves money every round' do
    expect(Array.new(ROUNDS) { round[:total] }.uniq).to eq([ 2_000_000 ])
  end

  it 'locks in id order regardless of the order the caller wrote' do
    # The claim that makes the above possible: the statement binds the folded
    # set and lets the database order it, so two opposite request orders issue
    # the same lock sequence.
    seed_everything
    captured = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      captured << payload[:sql] if payload[:sql] == FirmLocker::SQL
    end

    submit_through_real_stack(
      request_body(payer_firm_uuid: PAYER_TWO,
                   payments: [ [ PAYEE_Z, '300' ], [ PAYEE_Y, '200' ], [ PAYEE_X, '100' ] ])
    )

    ActiveSupport::Notifications.unsubscribe(subscriber)
    expect(captured).to eq([ FirmLocker::SQL ])
  end
end
