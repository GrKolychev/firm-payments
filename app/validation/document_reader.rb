require 'json'

# Stage 2 of research.md section 4: raw bytes in, either a parsed document or
# one fault out. Works on bytes, never on `params` — the parameter registry is
# empty and the controller never touches it.
#
# Every refusal here is a 400: the body is not in accordance with the contract.
# Nothing in this file reads stored data or checks out a connection, so a body
# refused here never reaches the database.
module DocumentReader
  # contracts/openapi.yaml, `BadRequest.error` and its `notJson` example.
  MALFORMED_RULE = 'must be a single valid UTF-8 JSON object'
  DUPLICATE_RULE = 'an object must not carry the same key twice'

  # research.md section 3, as corrected by T027: two options, because json 3.x
  # removed `create_additions` from `parse` and never creates additions anyway.
  #
  # `allow_duplicate_key: false` is passed explicitly so the behaviour is a
  # property of this repository rather than of whichever json version resolves —
  # the gem's default changed at 2.13 and again at 3.0, and FR-009f forbids the
  # platform silently picking one of two values.
  #
  # `max_nesting: 4` admits the contract's own shape, which is depth 3, with one
  # level of slack. The gem's default of 100 would admit documents the contract
  # cannot describe.
  PARSE_OPTIONS = { allow_duplicate_key: false, max_nesting: 4 }.freeze

  # The gem reports a duplicate key as a ParserError whose message opens with
  # `duplicate key "name"`. Matched so the caller gets the specific code
  # contracts/openapi.yaml names rather than a generic malformed_body.
  DUPLICATE_KEY_MESSAGE = /\Aduplicate key "(?<key>.*)" at /

  Result = Struct.new(:document, :fault) do
    def ok? = fault.nil?
  end

  module_function

  def read(bytes)
    text = bytes.to_s.dup.force_encoding(Encoding::UTF_8)

    # The pre-check. Note what T027 found: this catches a lone continuation
    # byte, a truncated sequence, an overlong encoding and an encoded surrogate,
    # but *not* a UTF-16 or UTF-32 body, whose bytes are valid UTF-8. Those are
    # refused by the parser below instead, with the same 400.
    return malformed unless text.valid_encoding?

    document = JSON.parse(text, **PARSE_OPTIONS)

    # research.md section 3: a root that is not an object is caught by the type
    # check here rather than by the parser, which accepts `[]`, `42` and a bare
    # string quite happily.
    return malformed unless document.is_a?(Hash)

    Result.new(document, nil)
  rescue JSON::ParserError => e
    # JSON::NestingError is a subclass, so over-nesting arrives here too.
    duplicate_key_fault(e) || malformed
  rescue EncodingError
    # Not reachable through the pre-check above, and caught anyway: FR-009b
    # admits no caller input that produces a 500.
    malformed
  end

  def malformed
    Result.new(nil, Fault.new(error: :malformed_body, field: '', rule: MALFORMED_RULE))
  end

  def duplicate_key_fault(error)
    match = DUPLICATE_KEY_MESSAGE.match(error.message)
    return nil if match.nil?

    # The key the gem names, not a full dotted path: the duplicate is found
    # during parsing, so the structural position is not available without
    # hand-writing a parser, which Principle II rules out. The key name is what
    # the dependency reports and is not embellished into a path it cannot know.
    Result.new(nil, Fault.new(error: :duplicate_key, field: match[:key], rule: DUPLICATE_RULE))
  end
end
