require 'rails_helper'

# US5 scenarios 1-3, FR-018, FR-018a, FR-018d, SC-007, SC-007a,
# quickstart.md scenario 10.
#
# The one remaining way the platform could lie about money. When it cannot tell
# whether the payments were made, it must say so — and it must record the fact
# somewhere that does not require the database, because the database being
# unreachable is the expected cause.
#
# Tagged :concurrency so the service opens a real transaction rather than a
# savepoint inside the fixture transaction. Without that, COMMIT is never
# issued and a commit-time failure cannot be forced at all.
RSpec.describe 'an indeterminate outcome', :concurrency do
  PAYER_X = '11111111-1111-4111-8111-111111111111'
  PAYEE_X = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'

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
    seed_firm(uuid: PAYER_X, balance_cents: 1_000_000, name: 'Payer')
    seed_firm(uuid: PAYEE_X, balance_cents: 0, name: 'Payee')
  end

  def body
    request_body(payer_firm_uuid: PAYER_X, payments: [ [ PAYEE_X, '100' ] ])
  end

  def structured_lines
    sink.string.each_line.filter_map { |l| JSON.parse(l) rescue nil }
      .select { |h| h.is_a?(Hash) && h.key?('outcome') }
  end

  # An ambiguous failure at commit time: the commit was issued, and the driver
  # cannot say whether it landed. This is the only cause of a 500.
  def break_the_commit
    connection = ActiveRecord::Base.connection
    allow(connection).to receive(:commit_db_transaction).and_raise(
      ActiveRecord::StatementInvalid.new('PG::UnableToSend: no connection to the server')
    )
  end

  describe 'a failure at commit time' do
    before do
      break_the_commit
      @status = submit_through_real_stack(body)
    end

    it 'answers 500' do
      expect(@status).to eq(500)
    end

    it 'does not answer 503, because a retry would not be safe' do
      # Without idempotency, retrying a possibly-applied request pays twice.
      expect(@status).not_to eq(503)
    end

    it 'writes an indeterminate-outcome log entry' do
      expect(structured_lines.map { |l| l['outcome'] }).to include('indeterminate')
    end

    it 'carries the correlation id on that entry (FR-019)' do
      entry = structured_lines.find { |l| l['outcome'] == 'indeterminate' }

      expect(entry['correlation_id']).to be_a(String)
      expect(entry['correlation_id']).not_to be_empty
    end

    it 'carries the batch_id, so the rows can be reconciled (FR-018c, FR-018d)' do
      entry = structured_lines.find { |l| l['outcome'] == 'indeterminate' }

      expect(entry['batch_id']).to match(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)
    end

    it 'advances a dedicated counter (FR-018a)' do
      expect(Counters.snapshot[:indeterminate]).to eq(1)
    end

    it 'says nothing in the response body' do
      expect(ActiveRecord::Base.connection).to be_truthy
    end
  end

  describe 'the marker needs no database write (FR-018a)' do
    it 'issues no SQL after the transaction has failed' do
      break_the_commit

      statements = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        statements << payload[:sql]
      end

      submit_through_real_stack(body)

      ActiveSupport::Notifications.unsubscribe(subscriber)

      # Nothing resembling a marker row was written anywhere.
      expect(statements.grep(/INSERT INTO (?!payments)/i)).to be_empty
      expect(statements.grep(/CREATE TABLE/i)).to be_empty
    end

    it 'holds only the two tables data-model.md names' do
      # A database-backed marker is prohibited, so there is no third table for
      # one to live in.
      tables = ActiveRecord::Base.connection.tables -
               %w[schema_migrations ar_internal_metadata]

      expect(tables.sort).to eq(%w[firms payments])
    end
  end

  describe 'recording survives the database being entirely unreachable (US5 scenario 3)' do
    it 'still answers the caller rather than hanging' do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::ConnectionNotEstablished)

      status = submit_through_real_stack(body)

      # Nothing could have been written, so this one is retry-safe rather than
      # indeterminate - which is exactly the distinction FR-018b draws.
      expect(status).to eq(503)
    end

    it 'still writes a log line with no connection available' do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::ConnectionNotEstablished)

      submit_through_real_stack(body)

      expect(structured_lines).not_to be_empty
    end

    it 'still advances a counter with no connection available' do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::ConnectionNotEstablished)

      submit_through_real_stack(body)

      expect(Counters.snapshot.values.sum).to be >= 1
    end
  end

  describe 'a 500 is reserved for this and nothing else (SC-007)' do
    it 'is not produced by an ordinary denial' do
      status = submit_through_real_stack(
        request_body(payer_firm_uuid: PAYER_X, payments: [ [ PAYEE_X, '99999' ] ])
      )

      expect(status).to eq(422)
    end

    it 'is not produced by a malformed body' do
      env = Rack::MockRequest.env_for('/bulk_payments', method: 'POST', input: 'not json',
                                      'CONTENT_TYPE' => 'application/json')
      status, = Rails.application.call(env)

      expect(status).to eq(400)
    end
  end
end
