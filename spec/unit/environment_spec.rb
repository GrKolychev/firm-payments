require 'rails_helper'

# research.md §1, quickstart.md Setup. Principle VI does not accept a version
# taken on trust: each of the three is read out of the running process or the
# running server, not out of a pin file.
RSpec.describe 'the running environment' do
  it 'runs Ruby 4.0.10' do
    expect(RUBY_VERSION).to eq('4.0.10')
  end

  it 'runs Rails 8.1.4.1' do
    expect(Rails.version).to eq('8.1.4.1')
  end

  it 'runs PostgreSQL 18' do
    reported = ActiveRecord::Base.connection.select_value('SELECT version()')
    expect(reported).to start_with('PostgreSQL 18.')
  end
end
