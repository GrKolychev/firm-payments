require 'rails_helper'

# research.md §9, FR-018b. A lock wait that is bounded is what turns an
# indefinite block into an error the classifier can answer 503 to.
#
# Both values are asserted on the connection the application itself checks out
# of its own pool — not on a session the example configured for itself. A
# timeout set anywhere else proves nothing about the money path.
RSpec.describe 'the application database connection' do
  def application_connection_setting(name)
    ActiveRecord::Base.connection.select_value("SHOW #{name}")
  end

  it 'bounds how long a statement will wait for a row lock' do
    expect(application_connection_setting('lock_timeout')).to eq('2s')
  end

  it 'bounds how long a statement may run' do
    expect(application_connection_setting('statement_timeout')).to eq('5s')
  end
end
