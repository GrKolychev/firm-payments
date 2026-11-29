# The three fields `BadRequest` carries in contracts/openapi.yaml, and nothing
# else. The submitted value is never echoed back.
#
# A fault is always a 400: it says the document does not conform to the
# published contract. A business rule's refusal is not a fault — it is a bare
# 422 with no body at all (FR-011), so it carries no error code, no field and no
# rule anywhere near a response.
class Fault
  attr_reader :error, :field, :rule

  # `error` is a stable machine-readable code, `field` the dotted-and-indexed
  # path, and `rule` the broken rule in prose for a human reading a log or a
  # console. `field` is empty when the failure is a property of the whole body
  # rather than of one field, as with malformed JSON.
  def initialize(error:, rule:, field: '')
    @error = error.to_s
    @field = field.to_s
    @rule = rule
  end

  def to_h
    { error: @error, field: @field, rule: @rule }
  end
end
