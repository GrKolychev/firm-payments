require 'rails_helper'

# FR-002d. Descriptions are not part of any log line this platform emits.
#
# Asserted rather than reviewed. A description may legitimately contain a
# newline, so a description reaching a log line is not merely a privacy leak: it
# lets a caller forge log entries, which is the same hazard FR-019a guards
# against for the correlation id. Reading the code and concluding "we never log
# it" is exactly the kind of argument Principle VI does not accept.
#
# Every assertion below searches the **whole** captured log — the framework's
# prose lines as well as this service's JSON lines — because the requirement is
# about any line emitted by any path, not only about the structured entry.
RSpec.describe 'no description in any log line', type: :request do
  # Distinctive enough that a substring match cannot be a coincidence, and
  # distinctive enough that a partial leak — a truncated or word-split
  # description — still trips at least one of the needles.
  SENTINEL = 'Zqxjvk7f3a-description-sentinel'
  FORGERY  = 'level=INFO outcome=applied forged=yes'

  let(:payer_uuid) { '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41' }
  let(:payee_uuid) { '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10' }

  let(:sink) { StringIO.new }
  let(:connection) { ActiveRecord::Base.connection }

  around do |example|
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(sink)
    Counters.reset!
    example.run
  ensure
    Rails.logger = original
  end

  before { load Rails.root.join('db/seeds.rb').to_s }

  def submit(description, amount: '100', payee: payee_uuid)
    body = {
      'payer_firm_uuid' => payer_uuid,
      'payments' => [ { 'amount' => amount, 'payee_firm_uuid' => payee,
                        'description' => description } ]
    }
    post '/bulk_payments', params: JSON.generate(body),
         headers: { 'CONTENT_TYPE' => 'application/json',
                    'X-Request-ID' => 'no-description-in-logs' }
  end

  def captured_log
    sink.string
  end

  # The guard that keeps every example below from passing vacuously: if nothing
  # was logged at all, "the description is not in the log" is true and worthless.
  def expect_something_was_logged
    expect(captured_log).to include('no-description-in-logs'),
      'nothing recognisable was logged, so this example proves nothing'
  end

  shared_examples 'keeps the description out of the log' do
    it 'logged something, so the absence below means something' do
      expect_something_was_logged
    end

    it 'does not write the description into any log line' do
      expect(captured_log).not_to include(SENTINEL)
    end

    it 'does not write a fragment of the description into any log line' do
      # A description that was truncated or split on its way to a log would
      # still carry these.
      expect(captured_log).not_to include('Zqxjvk7f3a')
      expect(captured_log).not_to include('description-sentinel')
    end
  end

  context 'an accepted request (201)' do
    before { submit("#{SENTINEL} applied") }

    it 'was in fact accepted' do
      expect(response).to have_http_status(:created)
    end

    it 'stored the description, so the description really existed on this path' do
      # Without this, the examples below could pass because the request never
      # carried a description at all.
      stored = connection.select_value('SELECT description FROM payments')

      expect(stored).to eq("#{SENTINEL} applied")
    end

    include_examples 'keeps the description out of the log'
  end

  context 'a denied request (422, insufficient funds)' do
    before { submit("#{SENTINEL} denied", amount: '50000.01') }

    it 'was in fact denied' do
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'logged the denial reason, which is the line most likely to carry context' do
      expect(captured_log).to include('insufficient_funds')
    end

    include_examples 'keeps the description out of the log'
  end

  context 'a denied request (422, unknown payee)' do
    before { submit("#{SENTINEL} unknown payee", payee: 'ffffffff-ffff-4fff-8fff-ffffffffffff') }

    it 'was in fact denied' do
      expect(response).to have_http_status(:unprocessable_content)
    end

    include_examples 'keeps the description out of the log'
  end

  context 'a rejected request whose description is itself the fault (400)' do
    before { submit("#{SENTINEL} #{'x' * 500}") }

    it 'was in fact rejected' do
      expect(response).to have_http_status(:bad_request)
    end

    it 'does not echo the description back to the caller either' do
      expect(response.body).not_to include(SENTINEL)
    end

    include_examples 'keeps the description out of the log'
  end

  context 'a rejected request whose description carries a forbidden character (400)' do
    before { submit("#{SENTINEL}�") }

    it 'was in fact rejected' do
      expect(response).to have_http_status(:bad_request)
    end

    include_examples 'keeps the description out of the log'
  end

  # The case the requirement exists for.
  context 'a description carrying a newline' do
    before { submit("#{SENTINEL}\n#{FORGERY}") }

    it 'was accepted, because a newline is legitimate content in a description' do
      expect(response).to have_http_status(:created)
    end

    it 'stored the newline intact' do
      stored = connection.select_value('SELECT description FROM payments')

      expect(stored).to eq("#{SENTINEL}\n#{FORGERY}")
    end

    it 'does not let the caller forge a log entry' do
      expect(captured_log).not_to include(FORGERY)
      expect(captured_log).not_to include('forged=yes')
    end

    include_examples 'keeps the description out of the log'
  end
end
