require 'spec_helper'
ENV['RAILS_ENV'] ||= 'test'
require_relative '../config/environment'
abort("The Rails environment is running in production mode!") if Rails.env.production?
require 'rspec/rails'

# Ensures that the test database schema matches the current schema file.
begin
  ActiveRecord::Migration.maintain_test_schema!
rescue ActiveRecord::PendingMigrationError => e
  abort e.to_s.strip
end

RSpec.configure do |config|
  config.fixture_paths = [ Rails.root.join('spec/fixtures') ]

  # Transactional fixtures are ON by default: unit, request, hostile and
  # integration examples each run inside a transaction that is rolled back.
  config.use_transactional_fixtures = true

  # The `:concurrency` tag turns them OFF and cleans by truncation instead
  # (research.md §11). Threads driving overlapping requests need independent
  # connections, which a shared wrapping transaction would defeat — the example
  # would prove nothing, which is worse than no example.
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

  config.filter_rails_from_backtrace!
end
