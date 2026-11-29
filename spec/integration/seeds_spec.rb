require 'rails_helper'

# The three firms of docs/challenge.md. research.md §6 — the stored text is not
# normalized, so each identifier is asserted spelled exactly as the challenge
# writes it, not folded.
RSpec.describe 'db/seeds.rb' do
  CHALLENGE_FIRMS = [
    { name: 'Pinecrest CPA Group', balance_cents: 5_000_000, uuid: '3f1c9a2e-7b4d-4c1e-9a55-2d8e6f0b7c41' },
    { name: 'Lopez Bookkeeping',   balance_cents:    50_000, uuid: '8b2e4c71-0d3a-4f6e-b1c9-5a7d2e9f4c10' },
    { name: 'Nair Tax Services',   balance_cents:   200_000, uuid: 'e5f18b3c-2a9d-4c07-8e6b-1d4a7f9c3b25' }
  ].freeze

  before { load Rails.root.join('db/seeds.rb').to_s }

  def seeded_firms
    ActiveRecord::Base.connection.exec_query(
      'SELECT name, balance_cents, uuid FROM firms ORDER BY id'
    ).to_a
  end

  it 'creates exactly the three firms the challenge seeds' do
    expect(seeded_firms.length).to eq(3)
  end

  CHALLENGE_FIRMS.each do |firm|
    it "creates #{firm[:name]} with #{firm[:balance_cents]} cents" do
      row = seeded_firms.find { |f| f['name'] == firm[:name] }

      expect(row).not_to be_nil, "no firm named #{firm[:name]} was seeded"
      expect(row['balance_cents']).to eq(firm[:balance_cents])
    end

    it "stores #{firm[:name]}'s identifier exactly as the challenge writes it" do
      # Asserted on the stored bytes, not on lower(uuid): the folding belongs to
      # the index and the lookup, not to storage (research.md §6).
      stored = seeded_firms.map { |f| f['uuid'] }

      expect(stored).to include(firm[:uuid])
    end
  end
end
