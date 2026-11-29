source "https://rubygems.org"

# The dependency set is exactly these five gems (Principle II, research.md §3, §11).
# Nothing else may be added: no HTTP client, no serializer, no validation gem.
# sqlite3 is deliberately absent, so substituting SQLite for PostgreSQL in a test
# asserting atomicity, locking or constraints is impossible rather than discouraged.
gem "rails", "8.1.4.1"
gem "pg"
gem "json"
gem "puma"

group :development, :test do
  gem "rspec-rails"
end
