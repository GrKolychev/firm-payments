require 'rails_helper'

# research.md §5, FR-003, FR-004b, FR-004c, Principle IV.
# Covers data-model.md `payments.amount_cents`.
RSpec.describe Amount do
  def parse(value) = described_class.parse(value)

  describe 'exact conversion to integer cents' do
    it 'converts whole dollars' do
      expect(parse('6250').cents).to eq(625_000)
    end

    it 'converts one decimal place by padding it, not by multiplying a fraction' do
      expect(parse('5800.5').cents).to eq(580_050)
    end

    # The two values below have no exact binary representation. That is the
    # point: if any Float touched this path, 1200.75 * 100 would land on
    # 120074.99999999999 and 0.10 * 100 on 10.000000000000002.
    it 'converts a value with no exact binary representation' do
      expect(parse('1200.75').cents).to eq(120_075)
    end

    it 'converts a sub-dollar value with no exact binary representation' do
      expect(parse('0.10').cents).to eq(10)
    end

    it 'returns an Integer, never a Float or a BigDecimal' do
      expect(parse('1200.75').cents).to be_an(Integer)
    end

    it 'converts the per-payment maximum exactly' do
      expect(parse('21474836.47').cents).to eq(2_147_483_647)
    end
  end

  describe 'shapes that are refused rather than adjusted (FR-003)' do
    {
      '0' => 'zero is not a positive amount',
      '-5.00' => 'a negative amount',
      '1.005' => 'three decimal places, never rounded to 100 or 101 cents',
      '1,200.75' => 'a thousands separator the contract does not define',
      '' => 'an empty string',
      '01.00' => 'a leading-zero form the contract does not define',
      '0.00' => 'zero written with decimals',
      ' 300' => 'leading whitespace',
      '300 ' => 'trailing whitespace',
      '1.' => 'a decimal point with no digits',
      '.5' => 'no integer part',
      '1e3' => 'exponent notation',
      '+300' => 'an explicit plus sign'
    }.each do |value, why|
      it "refuses #{value.inspect} — #{why}" do
        expect(parse(value).error).to eq(:invalid_amount)
        expect(parse(value).cents).to be_nil
      end
    end

    it 'refuses a JSON number rather than raising on it' do
      # The type check in stage 3 catches this first, but a caller-reachable
      # path may never raise (FR-009b).
      expect(parse(1200.75).error).to eq(:invalid_amount)
    end

    it 'refuses nil rather than raising on it' do
      expect(parse(nil).error).to eq(:invalid_amount)
    end
  end

  describe 'the per-payment business limit (FR-004b)' do
    it 'refuses one cent above the limit, distinguishably from a bad shape' do
      # A distinct code because contracts/openapi.yaml names two: a well-formed
      # amount that is too large is `amount_above_limit`, not `invalid_amount`.
      expect(parse('21474836.48').error).to eq(:amount_above_limit)
    end

    it 'refuses an amount far above the limit' do
      expect(parse('999999999999.99').error).to eq(:amount_above_limit)
    end

    it 'names the limit in cents as 2,147,483,647' do
      expect(described_class::MAX_CENTS).to eq(2_147_483_647)
    end
  end

  describe 'the request-total ceiling (FR-004c), asserted rather than inferred' do
    it 'bounds a full request at 1,000 times the per-payment limit' do
      expect(1_000 * described_class::MAX_CENTS).to eq(2_147_483_647_000)
    end

    it 'leaves that total far below the 64-bit maximum, so a sum cannot overflow' do
      sixty_four_bit_max = 9_223_372_036_854_775_807

      expect(1_000 * described_class::MAX_CENTS).to be < sixty_four_bit_max
    end
  end

  describe 'no float on the money path (Principle IV)' do
    it 'has no Float, BigDecimal or rounding anywhere in the file' do
      # Asserted against the source, because an exactness claim about a value is
      # weaker than the absence of the machinery that would break it.
      # Comments are stripped first: the claim is about the code, and the
      # file is allowed to explain in prose why that machinery is absent.
      code = File.readlines(Rails.root.join('app/validation/amount.rb'))
        .reject { |line| line.strip.start_with?('#') }
        .join

      expect(code).not_to match(/\bto_f\b|\bFloat\b|\bBigDecimal\b|\bround\b|\bceil\b|\bfloor\b/)
    end
  end
end
