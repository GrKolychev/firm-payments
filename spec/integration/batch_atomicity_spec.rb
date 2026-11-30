require 'rails_helper'

# US5 scenario 5, FR-014, FR-018c, data-model.md `payments.batch_id`.
#
# After an indeterminate outcome the caller does not know what happened, so the
# only thing that makes the question answerable is that the answer is binary:
# either every payment row of that request is present or none is, never part.
# This file injects a failure at each point on the write path and asserts that.
RSpec.describe 'a request is all or nothing', :concurrency do
  PAYER_B = '11111111-1111-4111-8111-111111111111'
  PAYEE_1 = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
  PAYEE_2 = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
  PAYEE_3 = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'

  PAYMENT_COUNT = 6

  let(:sink) { StringIO.new }

  around do |example|
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(sink)
    Counters.reset!
    example.run
  ensure
    Rails.logger = original
  end

  before do
    ActiveRecord::Base.connection.truncate_tables('payments', 'firms')
    seed_firm(uuid: PAYER_B, balance_cents: 1_000_000, name: 'Payer')
    seed_firm(uuid: PAYEE_1, balance_cents: 0, name: 'Payee 1')
    seed_firm(uuid: PAYEE_2, balance_cents: 0, name: 'Payee 2')
    seed_firm(uuid: PAYEE_3, balance_cents: 0, name: 'Payee 3')
  end

  # Six payments across three payees, so a partial write has somewhere to be
  # partial: three credit UPDATEs and one six-row INSERT.
  def body
    request_body(
      payer_firm_uuid: PAYER_B,
      payments: [ [ PAYEE_1, '100' ], [ PAYEE_2, '200' ], [ PAYEE_3, '300' ],
                  [ PAYEE_1, '400' ], [ PAYEE_2, '500' ], [ PAYEE_3, '600' ] ]
    )
  end

  def rows
    ActiveRecord::Base.connection.exec_query('SELECT * FROM payments ORDER BY id').to_a
  end

  describe 'with no failure injected' do
    before { @status = submit_through_real_stack(body) }

    it 'is applied' do
      expect(@status).to eq(201)
    end

    it 'writes every row' do
      expect(rows.length).to eq(PAYMENT_COUNT)
    end

    it 'gives them all one batch_id, so the group is exactly one request' do
      expect(rows.map { |r| r['batch_id'] }.uniq.length).to eq(1)
    end

    it 'finds the whole request by that batch_id (FR-018c)' do
      batch = rows.first['batch_id']

      found = ActiveRecord::Base.connection.exec_query(
        'SELECT count(*) AS n FROM payments WHERE batch_id = $1', 'reconcile',
        [ ActiveRecord::Relation::QueryAttribute.new('b', batch, ActiveRecord::Type::String.new) ]
      ).first['n']

      expect(found).to eq(PAYMENT_COUNT)
    end
  end

  # Each failure point is a different moment on the write path of research.md
  # section 8: after the debit, partway through the credits, after the last
  # credit, and at the commit itself.
  FAILURE_POINTS = {
    'at the commit' => lambda {
      allow(ActiveRecord::Base.connection).to receive(:commit_db_transaction)
        .and_raise(ActiveRecord::StatementInvalid.new('PG::UnableToSend'))
    },
    'immediately after the debit' => lambda {
      allow(BalanceWriter).to receive(:credit)
        .and_raise(ActiveRecord::StatementInvalid.new('PG::UnableToSend'))
    },
    'partway through the credits' => lambda {
      calls = 0
      allow(BalanceWriter).to receive(:credit).and_wrap_original do |original, **kwargs|
        calls += 1
        raise ActiveRecord::StatementInvalid.new('PG::UnableToSend') if calls == 2

        original.call(**kwargs)
      end
    },
    'after every credit, before the rows are written' => lambda {
      allow(PaymentWriter).to receive(:insert)
        .and_raise(ActiveRecord::StatementInvalid.new('PG::UnableToSend'))
    }
  }.freeze

  FAILURE_POINTS.each do |where, inject|
    describe "with a failure #{where}" do
      before do
        instance_exec(&inject)
        @status = submit_through_real_stack(body)
      end

      it 'answers a failure status, not 201' do
        expect([ 500, 503 ]).to include(@status)
      end

      it 'leaves either every row or none, never part (FR-014)' do
        expect([ 0, PAYMENT_COUNT ]).to include(rows.length)
      end

      it 'leaves no partial row group' do
        expect(rows.length).to eq(0)
      end

      it 'leaves every balance exactly as it was' do
        expect(balances).to eq(
          PAYER_B => 1_000_000, PAYEE_1 => 0, PAYEE_2 => 0, PAYEE_3 => 0
        )
      end

      it 'conserves money' do
        expect(total_held).to eq(1_000_000)
      end

      it 'leaves no row whose balance movement is missing' do
        # The invariant FR-014 states: there is no state in which a payment row
        # exists without its balance movements.
        written = ActiveRecord::Base.connection
          .select_value('SELECT COALESCE(SUM(amount_cents), 0) FROM payments')
        debited = 1_000_000 - balances[PAYER_B]

        expect(written).to eq(debited)
      end
    end
  end

  describe 'the batch_id of a failed request identifies nothing, which is the answer' do
    it 'reports zero rows for the batch_id in an indeterminate log entry' do
      # The reconciliation FR-018c describes, run for real: take the batch_id
      # off the log line and ask the database what it holds for that request.
      allow(ActiveRecord::Base.connection).to receive(:commit_db_transaction)
        .and_raise(ActiveRecord::StatementInvalid.new('PG::UnableToSend'))

      submit_through_real_stack(body)

      entry = sink.string.each_line.filter_map { |l| JSON.parse(l) rescue nil }
        .find { |h| h.is_a?(Hash) && h['outcome'] == 'indeterminate' }

      found = ActiveRecord::Base.connection.exec_query(
        'SELECT count(*) AS n FROM payments WHERE batch_id = $1', 'reconcile',
        [ ActiveRecord::Relation::QueryAttribute.new('b', entry['batch_id'],
                                                     ActiveRecord::Type::String.new) ]
      ).first['n']

      # Zero is a complete answer: the request was not applied, and the caller
      # can be told so without guessing.
      expect(found).to eq(0)
    end
  end

  describe 'two requests never share a group' do
    it 'keeps their rows separable by batch_id' do
      submit_through_real_stack(body)
      submit_through_real_stack(body)

      groups = rows.group_by { |r| r['batch_id'] }

      expect(groups.keys.length).to eq(2)
      expect(groups.values.map(&:length)).to eq([ PAYMENT_COUNT, PAYMENT_COUNT ])
    end
  end
end
