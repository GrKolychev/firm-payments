# FR-019, FR-019a, research.md §7.
#
# Sits at the very top of the middleware stack so it writes the response header
# for responses generated below it *and* by the framework — FR-019 admits no
# exception, including 404, 405 and 500.
class CorrelationId
  RESPONSE_HEADER = 'X-Request-ID'
  REQUEST_HEADER  = 'HTTP_X_REQUEST_ID'

  ENV_ID       = 'firm_payments.correlation_id'
  ENV_REPLACED = 'firm_payments.correlation_id_replaced'

  # 1 to 128 printable ASCII characters. Matched byte-wise against a binary copy
  # of the value: a header carrying invalid UTF-8 would otherwise raise
  # ArgumentError out of the regex, which is a caller-triggered 500 and so
  # forbidden by FR-009b. For a value made only of bytes in this range the byte
  # count and the character count are the same, so the bound is exact.
  ACCEPTABLE = /\A[\x20-\x7E]{1,128}\z/n

  def initialize(app)
    @app = app
  end

  def call(env)
    supplied = env[REQUEST_HEADER]
    adopted  = acceptable?(supplied)

    # Replacement, not rejection: a correlation id is a diagnostic and a request
    # must not fail for carrying a bad one (research.md §7). The replacement is
    # silent to the caller; the flag is here so the log can record that it
    # happened and why.
    id = adopted ? supplied.dup : SecureRandom.uuid

    env[ENV_ID]       = id
    env[ENV_REPLACED] = !adopted

    status, headers, body = @app.call(env)

    # Written on the way out, so it overwrites whatever any middleware below
    # chose — the id this service used is the id the caller is told.
    headers[RESPONSE_HEADER] = id

    [ status, headers, body ]
  end

  private

  def acceptable?(value)
    value.is_a?(String) && ACCEPTABLE.match?(value.b)
  end
end
