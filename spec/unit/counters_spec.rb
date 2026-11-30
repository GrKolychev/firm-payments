require 'rails_helper'

# Principle V and research.md §10. Counters are in-process and therefore
# per-instance. That is not shared state in the prohibited sense, but only on
# these terms: no counter is read while deciding any request, and no request's
# outcome depends on one. They are write-only observability, and the suite reads
# them to prove a reason was recorded.
#
# This spec asserts those terms, not merely that counting works.
RSpec.describe Counters do
  before { described_class.reset! }

  describe 'a per-reason counter advances when a reason is recorded (FR-011a)' do
    it 'advances the reason it was given' do
      described_class.record(:insufficient_funds)

      expect(described_class.snapshot[:insufficient_funds]).to eq(1)
    end

    it 'advances once per record' do
      3.times { described_class.record(:insufficient_funds) }

      expect(described_class.snapshot[:insufficient_funds]).to eq(3)
    end

    it 'keeps each reason on its own counter' do
      described_class.record(:insufficient_funds)
      described_class.record(:self_payment)
      described_class.record(:self_payment)

      expect(described_class.snapshot).to include(insufficient_funds: 1, self_payment: 2)
    end

    it 'reports zero for a reason never recorded, rather than omitting it from a lookup' do
      expect(described_class.snapshot[:never_happened]).to eq(0)
    end
  end

  describe 'counters are write-only' do
    it 'returns nothing from a record, so no caller can branch on a count' do
      # The sharp form of "decision-free": a recorder that hands back the new
      # value invites exactly the `if count > n` that Principle V forbids.
      expect(described_class.record(:insufficient_funds)).to be_nil
    end

    it 'hands out a copy, so a reader cannot alter the registry' do
      described_class.record(:insufficient_funds)
      taken = described_class.snapshot
      taken[:insufficient_funds] = 9_999

      expect(described_class.snapshot[:insufficient_funds]).to eq(1)
    end
  end

  describe 'no counter is read while deciding anything (Principle V)' do
    it 'is never read anywhere on the decision path' do
      # Asserted by scanning the real files rather than argued from intent.
      # Everything under app/ except app/observability itself is decision path:
      # middleware, validation, services, persistence, controllers.
      #
      # The scan looks for a *read*, not for any mention. Principle V forbids
      # reading a counter while deciding, not incrementing one — FR-011a
      # requires the increment, so a blanket ban would forbid the requirement
      # itself. `snapshot` is the only read there is, and `record` returns nil,
      # which an example above asserts, so an increment cannot be branched on.
      decision_path = Dir[Rails.root.join('app/**/*.rb')]
        .reject { |path| path.include?('/app/observability/') }

      offenders = decision_path.select { |path| File.read(path).include?('Counters.snapshot') }

      expect(offenders).to be_empty,
        "Principle V forbids reading a counter on the decision path, found in: #{offenders.inspect}"
    end
  end
end
