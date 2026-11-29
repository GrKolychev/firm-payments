require 'rails_helper'

# research.md §10, FR-018a, FR-011a, FR-018d.
#
# A unit spec: the component is driven directly, with no endpoint and no
# request. The lines are captured off a logger this example owns, so what is
# asserted is what the component wrote, not what some other part of the stack
# happened to log alongside it.
RSpec.describe StructuredLog do
  let(:sink) { StringIO.new }
  let(:logger) { ActiveSupport::Logger.new(sink) }

  def lines
    sink.string.each_line.map(&:chomp).reject(&:empty?)
  end

  def only_line
    expect(lines.length).to eq(1), "expected exactly one log line, got #{lines.length}: #{lines.inspect}"
    JSON.parse(lines.first)
  end

  describe 'one request, one line' do
    it 'emits exactly one line' do
      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'applied')

      expect(lines.length).to eq(1)
    end

    it 'emits a line that parses as JSON, so the suite asserts on a field and not a substring' do
      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'applied')

      expect { JSON.parse(lines.first) }.not_to raise_error
      expect(only_line).to be_a(Hash)
    end

    it 'carries the correlation id' do
      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'applied')

      expect(only_line['correlation_id']).to eq('abc-123')
    end

    it 'carries the outcome' do
      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'applied')

      expect(only_line['outcome']).to eq('applied')
    end
  end

  describe 'the fields FR-018d and FR-011a add' do
    it 'carries the batch_id for an accepted request, so one lookup leads to the rows' do
      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'applied',
                           batch_id: '11111111-1111-4111-8111-111111111111')

      expect(only_line['batch_id']).to eq('11111111-1111-4111-8111-111111111111')
    end

    it 'carries the reason for a denial' do
      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'denied',
                           reason: 'insufficient_funds')

      expect(only_line['reason']).to eq('insufficient_funds')
    end

    it 'omits a field that was not given rather than writing null' do
      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'applied')

      expect(only_line.keys).not_to include('reason')
      expect(only_line.keys).not_to include('batch_id')
    end
  end

  describe 'a value a caller controls cannot forge a line' do
    it 'does not split the line when a field carries a newline' do
      described_class.emit(logger: logger, correlation_id: "a\nb", outcome: 'applied')

      expect(lines.length).to eq(1)
    end

    it 'keeps the newline as data inside the JSON string' do
      described_class.emit(logger: logger, correlation_id: "a\nb", outcome: 'applied')

      expect(only_line['correlation_id']).to eq("a\nb")
    end
  end

  describe 'no database dependency (FR-018a)' do
    it 'writes nothing to the database, because the database being unreachable is the expected cause' do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end

      described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'indeterminate')

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty, "expected no SQL, got #{queries.inspect}"
    end

    it 'emits even with no database connection available at all' do
      # US5 scenario 3 runs this for real with the database unreachable. Here the
      # pool is taken away outright, which is the strongest form of the claim.
      allow(ActiveRecord::Base).to receive(:connection)
        .and_raise(ActiveRecord::ConnectionNotEstablished)

      expect {
        described_class.emit(logger: logger, correlation_id: 'abc-123', outcome: 'indeterminate')
      }.not_to raise_error

      expect(only_line['outcome']).to eq('indeterminate')
    end
  end
end
