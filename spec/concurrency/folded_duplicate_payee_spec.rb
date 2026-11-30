require 'rails_helper'

# US3 scenario 7, US4 scenario 33, FR-016b, FR-001a. The remainder of execution
# obligation 4.
#
# data-model.md, "Why the folding reaches past the index": a payee named twice —
# in the same case or in different cases — must be one locked row and one summed
# credit, while two separate payment rows are still written. All three parts are
# asserted here, for both spellings.
RSpec.describe 'a payee named twice', :concurrency do
  PAYER = '11111111-1111-4111-8111-111111111111'
  PAYEE = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
  OTHER = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'

  before do
    ActiveRecord::Base.connection.truncate_tables('payments', 'firms')
    seed_firm(uuid: PAYER, balance_cents: 1_000_000, name: 'Payer')
    seed_firm(uuid: PAYEE, balance_cents: 50_000, name: 'Payee')
    seed_firm(uuid: OTHER, balance_cents: 0, name: 'Other')
  end

  # Statements and the values bound to them.
  def capture
    events = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      events << { sql: payload[:sql], binds: payload[:type_casted_binds] }
    end
    status = yield
    ActiveRecord::Base.connection_pool.release_connection
    { status: status, events: events }
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  def submit(second_spelling)
    submit_through_real_stack(
      request_body(payer_firm_uuid: PAYER,
                   payments: [ [ PAYEE, '1000', 'first payment' ],
                               [ second_spelling, '200.75', 'second payment' ] ])
    )
  end

  def payment_rows
    ActiveRecord::Base.connection.exec_query('SELECT * FROM payments ORDER BY id').to_a
  end

  # The lock set reaches the adapter as a single PostgreSQL array literal -
  # "{a,b,c}" - which is itself the evidence that one array parameter is bound
  # rather than one placeholder per firm. Unwrapped here so the set can be
  # asserted element by element.
  def locked_set(events)
    literal = events.find { |e| e[:sql] == FirmLocker::SQL }[:binds].flatten.first

    literal.delete_prefix('{').delete_suffix('}').split(',')
  end

  shared_examples 'one locked row, one summed credit, two payment rows' do |label, spelling_of|
    context "when the payee is named twice #{label}" do
      let(:spelling) { instance_exec(&spelling_of) }

      it 'is accepted' do
        expect(submit(spelling)).to eq(201)
      end

      it 'locks that firm once, not twice (FR-016b)' do
        captured = capture { submit(spelling) }

        # The bound array is the distinct folded lock set: the payer and the
        # payee, two entries, never three.
        expect(locked_set(captured[:events])).to contain_exactly(PAYER, PAYEE)
      end

      it 'issues exactly one lock statement' do
        captured = capture { submit(spelling) }

        expect(captured[:events].count { |e| e[:sql] == FirmLocker::SQL }).to eq(1)
      end

      it 'credits it once, with the sum of both payments' do
        submit(spelling)

        expect(balances[PAYEE]).to eq(50_000 + 100_000 + 20_075)
      end

      it 'issues exactly one credit UPDATE for it' do
        captured = capture { submit(spelling) }

        expect(captured[:events].count { |e| e[:sql] == BalanceWriter::CREDIT_SQL }).to eq(1)
      end

      it 'still writes two separate payment rows' do
        submit(spelling)

        expect(payment_rows.length).to eq(2)
      end

      it 'writes both amounts separately, not one combined row' do
        submit(spelling)

        expect(payment_rows.map { |r| r['amount_cents'] }).to eq([ 100_000, 20_075 ])
      end

      it 'keeps each description on its own row' do
        submit(spelling)

        expect(payment_rows.map { |r| r['description'] }).to eq([ 'first payment', 'second payment' ])
      end

      it 'debits the payer the full total' do
        submit(spelling)

        expect(balances[PAYER]).to eq(1_000_000 - 120_075)
      end

      it 'conserves money' do
        submit(spelling)

        expect(total_held).to eq(1_000_000 + 50_000)
      end
    end
  end

  include_examples 'one locked row, one summed credit, two payment rows',
                   'in the same case', -> { PAYEE }
  include_examples 'one locked row, one summed credit, two payment rows',
                   'in different cases', -> { PAYEE.upcase }

  describe 'two distinct payees are still two locked rows' do
    it 'locks three firms when the payees genuinely differ' do
      captured = capture do
        submit_through_real_stack(
          request_body(payer_firm_uuid: PAYER,
                       payments: [ [ PAYEE, '1000' ], [ OTHER, '1000' ] ])
        )
      end
      # Without this the folding could be collapsing everything to one row and
      # the examples above would still pass.
      expect(locked_set(captured[:events])).to contain_exactly(PAYER, PAYEE, OTHER)
    end

    it 'issues two credit UPDATEs for two distinct payees' do
      captured = capture do
        submit_through_real_stack(
          request_body(payer_firm_uuid: PAYER,
                       payments: [ [ PAYEE, '1000' ], [ OTHER, '1000' ] ])
        )
      end

      expect(captured[:events].count { |e| e[:sql] == BalanceWriter::CREDIT_SQL }).to eq(2)
    end
  end
end
