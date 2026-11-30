require 'spec_helper'
ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
abort("The Rails environment is running in production mode!") if Rails.env.production?
require 'rspec/rails'
require 'rack/mock'

# Ensures that the test database schema matches the current schema file.
begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

# T049. Fires requests at the **real** Rack application from real threads.
#
# `Rails.application.call` is the production entry point, so an example using it
# exercises the whole assembled stack — CorrelationId, RawBodyGate, the
# controller, the service and the one transaction — and returns a real HTTP
# status. Rack::Test and the Rails integration helpers are not thread-safe and
# are deliberately not used here; calling the app directly is both safer and a
# truer test, since it is the same path Puma takes.
#
# Each thread checks out its own connection from the pool, which is what makes
# the overlap real. A shared wrapping transaction would defeat that entirely,
# which is why the `:concurrency` tag turns transactional fixtures off
# (research.md section 11).
module ConcurrentRequests
  def request_body(payer_firm_uuid:, payments:)
    JSON.generate(
      'payer_firm_uuid' => payer_firm_uuid,
      'payments' => payments.map { |(payee, amount, description)|
        { 'amount' => amount, 'payee_firm_uuid' => payee,
          'description' => description || 'Concurrent payment' }
      }
    )
  end

  # Returns the HTTP status, or the exception class name if one escaped the
  # application — which is how a deadlock reaching a caller would show up.
  def submit_through_real_stack(body)
    env = Rack::MockRequest.env_for(
      '/bulk_payments', method: 'POST', input: body, 'CONTENT_TYPE' => 'application/json'
    )

    status, _headers, response = Rails.application.call(env)
    response.close if response.respond_to?(:close)
    status
  rescue StandardError => e
    e.class.name
  end

  # Starts every request, releases them together, and returns their statuses.
  # The latch matters: without it the first thread can finish before the last
  # has started, and the example would not overlap at all.
  def fire_together(bodies)
    latch = Queue.new
    threads = bodies.map do |body|
      Thread.new do
        latch.pop
        submit_through_real_stack(body)
      end
    end

    bodies.length.times { latch << :go }
    threads.map(&:value)
  ensure
    ActiveRecord::Base.connection_pool.release_connection
  end

  def balances
    ActiveRecord::Base.connection
      .exec_query('SELECT uuid, balance_cents FROM firms')
      .to_h { |row| [ row['uuid'], row['balance_cents'] ] }
  end

  def total_held
    ActiveRecord::Base.connection.select_value('SELECT COALESCE(SUM(balance_cents), 0) FROM firms')
  end

  def payment_count
    ActiveRecord::Base.connection.select_value('SELECT count(*) FROM payments')
  end

  def seed_firm(uuid:, balance_cents:, name: 'Firm')
    ActiveRecord::Base.connection.exec_query(
      'INSERT INTO firms (name, balance_cents, uuid) VALUES ($1, $2, $3)', 'seed',
      [ ActiveRecord::Relation::QueryAttribute.new('n', name, ActiveRecord::Type::String.new),
        ActiveRecord::Relation::QueryAttribute.new('b', balance_cents,
                                                   ActiveRecord::Type::BigInteger.new),
        ActiveRecord::Relation::QueryAttribute.new('u', uuid, ActiveRecord::Type::String.new) ]
    )
  end
end

RSpec.configure do |config|
  config.fixture_paths = [ Rails.root.join('spec/fixtures') ]

  # Transactional fixtures are ON by default: unit, request, hostile and
  # integration examples each run inside a transaction that is rolled back.
  config.use_transactional_fixtures = true

  # The `:concurrency` tag turns them OFF and cleans by truncation instead
  # (research.md section 11). Threads driving overlapping requests need
  # independent connections, which a shared wrapping transaction would defeat —
  # the example would prove nothing, which is worse than no example.
  #
  # This is an `around` hook on purpose: rspec-rails opens the fixture
  # transaction from a `prepend_before` hook, and `around` runs outside that,
  # so the flag is cleared before the transaction would have been opened.
  config.around(:each, :concurrency) do |example|
    self.use_transactional_tests = false
    example.run
    connection = ActiveRecord::Base.connection
    tables = connection.tables - %w[schema_migrations ar_internal_metadata]
    connection.truncate_tables(*tables) if tables.any?
  end

  # Autoloading is thread-safe but lazy, and a constant first resolved inside a
  # worker thread would make the first iteration measure loading rather than
  # locking. Everything is loaded once, before any thread starts.
  config.before(:each, :concurrency) { Rails.application.eager_load! }

  config.include ConcurrentRequests, :concurrency

  config.filter_rails_from_backtrace!
end
