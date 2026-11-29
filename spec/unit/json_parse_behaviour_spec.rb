require 'rails_helper'

# Execution obligation 1 of plan.md, the part `document_reader.rb` depends on.
#
# This drives the **installed** json gem with the exact options of
# research.md section 3 and asserts what it actually does. Documentation is not
# a basis for any claim here: the gem's `allow_duplicate_key` default changed at
# 2.13 and changes again at 3.0, `max_nesting`'s default is a gem decision, and
# the changelog states nothing at all about trailing data or invalid UTF-8.
#
# The endpoint-level half of the obligation - the whole FR-009g corpus against
# the running endpoint - is T078.
RSpec.describe 'the installed json gem, driven as research.md section 3 specifies' do
  # research.md section 3 names a third option, `create_additions: false`.
  # json 3.2.0 does not accept it: `JSON.parse({}, create_additions: false)`
  # raises `ArgumentError: unknown keyword: create_additions`. The option was
  # removed from `parse` in the 3.x line. Its intent is unaffected and is now
  # unconditional, which the last example in this file asserts by execution.
  # This is the obligation working as designed: the finding is recorded in
  # research.md section 3 rather than worked around silently.
  OPTIONS = { allow_duplicate_key: false, max_nesting: 4 }.freeze

  def parse(text) = JSON.parse(text, **OPTIONS)

  # The pre-check that runs on the raw bytes before JSON ever sees them.
  def utf8_valid?(bytes) = bytes.dup.force_encoding(Encoding::UTF_8).valid_encoding?

  it 'reports which json version these findings are about' do
    # Recorded so a future upgrade that changes any of this is traceable.
    puts "    [json #{JSON::VERSION}]"
    expect(JSON::VERSION).to be_a(String)
  end

  describe 'the five FR-009f hazards' do
    it 'raises on a duplicate key at the top level, differing values' do
      expect { parse('{"payer_firm_uuid":"a","payer_firm_uuid":"b"}') }
        .to raise_error(JSON::ParserError)
    end

    it 'raises on a duplicate key at the top level, identical values' do
      # The platform must not pick one of two values even when they agree:
      # first-wins and last-wins parsers would still be reading a document the
      # contract does not define.
      expect { parse('{"payer_firm_uuid":"a","payer_firm_uuid":"a"}') }
        .to raise_error(JSON::ParserError)
    end

    it 'raises on a duplicate key nested inside a payment' do
      expect { parse('{"payments":[{"amount":"1","amount":"2"}]}') }
        .to raise_error(JSON::ParserError)
    end

    it 'parses a non-object root, leaving the root type to the reader' do
      # research.md section 3: a root that is not an object is caught by the
      # type check that follows, not by the parser.
      expect(parse('[]')).to eq([])
      expect(parse('"a string"')).to eq('a string')
      expect(parse('42')).to eq(42)
    end

    it 'accepts the depth the contract itself has, which is 3' do
      document = '{"payer_firm_uuid":"a","payments":[{"amount":"1"}]}'

      expect { parse(document) }.not_to raise_error
    end

    it 'raises on nesting past max_nesting: 4' do
      expect { parse('{"a":{"b":{"c":{"d":{"e":1}}}}}') }
        .to raise_error(JSON::NestingError)
    end

    it 'raises on trailing garbage after the document' do
      expect { parse('{} garbage') }.to raise_error(JSON::ParserError)
    end

    it 'raises on a second document after the first' do
      expect { parse('{}{}') }.to raise_error(JSON::ParserError)
    end

    it 'catches a lone continuation byte in the pre-check, before json sees it' do
      expect(utf8_valid?("{\"a\":\"\x80\"}".b)).to be(false)
    end

    it 'catches a truncated multi-byte sequence in the pre-check' do
      expect(utf8_valid?("{\"a\":\"\xC3\"}".b)).to be(false)
    end

    it 'catches an overlong encoding in the pre-check' do
      expect(utf8_valid?("{\"a\":\"\xC0\xAF\"}".b)).to be(false)
    end

    it 'catches an encoded surrogate in the pre-check' do
      expect(utf8_valid?("{\"a\":\"\xED\xA0\x80\"}".b)).to be(false)
    end

    it 'passes a valid UTF-8 body through the pre-check' do
      expect(utf8_valid?("{\"a\":\"café\"}".b)).to be(true)
    end
  end

  describe 'bodies that are not a document at all' do
    it 'raises on an empty body' do
      expect { parse('') }.to raise_error(JSON::ParserError)
    end

    it 'raises on a whitespace-only body' do
      expect { parse("  \t\n ") }.to raise_error(JSON::ParserError)
    end

    it 'raises on a truncated document' do
      expect { parse('{"payer_firm_uuid":"a",') }.to raise_error(JSON::ParserError)
    end

    it 'raises on an unterminated string' do
      expect { parse('{"payer_firm_uuid":"a') }.to raise_error(JSON::ParserError)
    end

    it 'raises on a UTF-8 byte-order mark before the document' do
      bom_document = "\xEF\xBB\xBF{}".dup.force_encoding(Encoding::UTF_8)

      expect { parse(bom_document) }.to raise_error(JSON::ParserError)
    end

    # research.md section 3 lists "a body encoded as UTF-16 or UTF-32" among the
    # cases the UTF-8 pre-check catches. By execution it does not, and the
    # reason is arithmetic rather than subtle: UTF-16BE "{}" is the four bytes
    # 00 7B 00 7D, and NUL, "{", NUL, "}" is *valid* UTF-8. So the pre-check
    # passes the body through and the parser refuses it instead.
    #
    # The caller-visible outcome is unchanged - both are 400, which is all the
    # contract promises - so this is recorded as a correction to the mechanism,
    # not to any decision. These two examples assert the real sequence.
    it 'passes a UTF-16 body through the pre-check, because those bytes are valid UTF-8' do
      expect(utf8_valid?('{}'.encode(Encoding::UTF_16BE).b)).to be(true)
    end

    it 'refuses a UTF-16 body at the parser instead' do
      utf16 = '{}'.encode(Encoding::UTF_16BE).b.dup.force_encoding(Encoding::UTF_8)

      expect { parse(utf16) }.to raise_error(JSON::ParserError)
    end

    it 'passes a UTF-32 body through the pre-check for the same reason' do
      expect(utf8_valid?('{}'.encode(Encoding::UTF_32BE).b)).to be(true)
    end

    it 'refuses a UTF-32 body at the parser instead' do
      utf32 = '{}'.encode(Encoding::UTF_32BE).b.dup.force_encoding(Encoding::UTF_8)

      expect { parse(utf32) }.to raise_error(JSON::ParserError)
    end
  end

  describe 'string literals' do
    it 'raises on a raw unescaped newline inside a string literal' do
      # FR-002b permits a newline as description *content*, but it must arrive
      # as an escape. The raw form is a 400 from the parser, not from the
      # description rule - research.md section 3 names this as one of the two
      # most likely to be got wrong.
      expect { parse("{\"a\":\"line\none\"}") }.to raise_error(JSON::ParserError)
    end

    it 'raises on a raw control byte inside a string literal' do
      expect { parse("{\"a\":\"tab\there\"}") }.to raise_error(JSON::ParserError)
    end

    it 'raises on an unpaired surrogate escape' do
      expect { parse('{"a":"\ud800"}') }.to raise_error(JSON::ParserError)
    end
  end

  describe 'non-JSON that looks like JSON' do
    {
      'a trailing comment' => '{"a":1} // trailing comment',
      'single-quoted strings' => "{'a':1}",
      'unquoted keys' => '{a:1}',
      'a trailing comma in an object' => '{"a":1,}',
      'a trailing comma in an array' => '{"a":[1,]}',
      'NaN' => '{"a":NaN}',
      'Infinity' => '{"a":Infinity}',
      'negative Infinity' => '{"a":-Infinity}'
    }.each do |what, document|
      it "raises on #{what}" do
        expect { parse(document) }.to raise_error(JSON::ParserError)
      end
    end
  end

  describe 'documents json accepts, leaving the refusal to a later stage' do
    it 'parses an amount sent as a JSON number, leaving the type check to stage 3' do
      expect(parse('{"payments":[{"amount":1200.75}]}')).to be_a(Hash)
    end

    it 'parses payments sent as an object, leaving the type check to stage 3' do
      expect(parse('{"payments":{}}')).to be_a(Hash)
    end

    it 'parses a number too large to represent exactly, leaving it to stage 3' do
      expect { parse('{"a":1e400}') }.not_to raise_error
    end

    it 'parses an escaped NUL, leaving the description rule to refuse it' do
      expect(parse('{"a":"x\u0000y"}')['a']).to eq("x\u0000y")
    end

    it 'parses U+FFFD, leaving the description rule to refuse it' do
      expect(parse('{"a":"x�y"}')['a']).to eq("x�y")
    end
  end

  describe 'documents that must be accepted and preserved' do
    it 'stores an escaped newline intact' do
      expect(parse('{"a":"two\nlines"}')['a']).to eq("two\nlines")
    end

    it 'stores an escaped tab intact' do
      expect(parse('{"a":"a\tb"}')['a']).to eq("a\tb")
    end

    it 'reads 500 surrogate escape pairs as 500 code points, not 1,000 or 2,000' do
      # A surrogate escape pair is one code point, so a 500-pair description is
      # 2,000 bytes and must be accepted. Counting UTF-16 units would reject it
      # and counting bytes would reject it four times over.
      pair = '😀'
      value = parse("{\"a\":\"#{pair * 500}\"}")['a']

      expect(value.length).to eq(500)
      expect(value.bytesize).to eq(2_000)
    end

    it 'stores a unicode escape of an ASCII character as the character it denotes' do
      expect(parse('{"a":"b"}')).to eq({ 'a' => 'b' })
    end
  end

  describe 'additions are never created' do
    it 'does not instantiate a class named by json_class, with no option needed' do
      # What research.md section 3 wanted `create_additions: false` for. In json
      # 3.2.0 `parse` never creates additions and cannot be asked to, so the
      # guarantee is stronger than the option would have made it: a document
      # carrying `json_class` is data, not a deserialisation gadget.
      parsed = parse('{"json_class":"Struct","v":[1]}')

      expect(parsed).to be_a(Hash)
      expect(parsed['json_class']).to eq('Struct')
    end

    it 'rejects the option research.md section 3 names, which is why it is not passed' do
      expect { JSON.parse('{}', create_additions: false) }
        .to raise_error(ArgumentError, /unknown keyword: create_additions/)
    end
  end
end
