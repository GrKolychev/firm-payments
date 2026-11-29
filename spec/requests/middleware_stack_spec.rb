require 'rails_helper'

# Execution obligation 3 of plan.md, which may not be argued from configuration
# intent: the assertions below read `Rails.application.middleware` — the real
# assembled stack — and `ActionDispatch::Request.parameter_parsers`, the real
# registry, rather than anything config/application.rb says it meant to do.
#
# FR-009b forbids any caller input from producing a 500. A framework parser that
# raises where the application does not rescue is exactly how that guarantee is
# lost, so the parser is removed rather than wrapped (research.md §2).
RSpec.describe 'the assembled middleware stack' do
  # Anything that reads or rewrites the request body before the application sees
  # it, or that expands an encoded body.
  BODY_READERS = %r{
    Parser | Params | MethodOverride | JSONBody |
    Decompress | Deflat | Inflate | Gzip | Brotli | Zstd
  }xi

  let(:assembled) { Rails.application.middleware.map(&:name) }

  it 'registers no parameter parser at all, so parsing is impossible rather than merely unused' do
    # Parameter parsing in Rails is lazy — it happens when `params` is first
    # touched — so an empty registry removes the possibility, not just the habit.
    expect(ActionDispatch::Request.parameter_parsers).to eq({})
  end

  it 'contains no body parser and no decompressor above the application' do
    offenders = assembled.grep(BODY_READERS)

    expect(offenders).to be_empty,
      "the assembled stack reads or rewrites the request body: #{offenders.inspect}"
  end

  it 'is asserted against the real stack rather than a configuration flag' do
    # Guards the two examples above from passing vacuously: if `middleware` ever
    # returns nothing, `grep` finds no offenders and the check means nothing.
    expect(assembled).to include('ActionDispatch::Executor')
  end
end
