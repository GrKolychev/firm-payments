# FR-009d, FR-009e, research.md section 2.
#
# Sits immediately beneath CorrelationId, above everything else. For the
# endpoint's path and method it settles the transport — content type, then size
# — and captures the body as raw bytes without ever parsing them. For any other
# request it passes through untouched, consuming nothing.
#
# The order matters and is asserted: content type first, so an oversized body
# with the wrong content type costs nothing at all.
class RawBodyGate
  PATH = '/bulk_payments'
  METHOD = 'POST'

  # FR-009d. "over 4 MiB" is the refusal, so 4 MiB exactly is admitted and
  # refused later on its content.
  MAX_BODY_BYTES = 4 * 1024 * 1024

  # Read in bounded chunks so an oversized body is abandoned as soon as it is
  # known to be oversized. The overshoot is at most one chunk, which is what
  # makes FR-009e's "without being read to its end" true in a measurable way
  # rather than only in spirit.
  CHUNK_BYTES = 64 * 1024

  ENV_RAW_BODY = 'firm_payments.raw_body'

  JSON_CONTENT_TYPE = %r{\Aapplication/json\s*(;|\z)}i

  def initialize(app)
    @app = app
  end

  def call(env)
    return @app.call(env) unless endpoint?(env)

    # Before touching the body.
    return refuse(415) unless json_content_type?(env['CONTENT_TYPE'])

    bytes = read_bounded(env['rack.input'])

    # `nil` means the ceiling was passed; the rest of the body is left
    # undrained on purpose.
    return refuse(413) if bytes.nil?

    env[ENV_RAW_BODY] = bytes

    @app.call(env)
  end

  private

  def endpoint?(env)
    env['REQUEST_METHOD'] == METHOD && env['PATH_INFO'] == PATH
  end

  def json_content_type?(value)
    JSON_CONTENT_TYPE.match?(value.to_s)
  end

  # Returns the bytes, still binary and unmodified, or nil once more than
  # MAX_BODY_BYTES has arrived. Never parses, never transcodes, never strips.
  def read_bounded(input)
    return ''.b if input.nil?

    buffer = ''.b

    while (chunk = input.read(CHUNK_BYTES))
      break if chunk.empty?

      buffer << chunk.b

      # Strictly greater: a body of exactly the ceiling is admitted.
      return nil if buffer.bytesize > MAX_BODY_BYTES
    end

    buffer
  end

  # An empty body, as every status but 400 carries in the contract. The
  # correlation id is written by CorrelationId above this middleware, so these
  # responses carry it without this file knowing about it.
  def refuse(status)
    [ status, { 'content-length' => '0' }, [] ]
  end
end
