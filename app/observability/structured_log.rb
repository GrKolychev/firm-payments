require 'json'

# FR-018a, FR-011a, FR-018d, research.md §10.
#
# JSON lines to the Rails logger — stdout in the container. No database: FR-018a
# forbids a database write as the means of recording an unknown outcome, because
# the database being unreachable is the expected cause of the outcome being
# unknown. Nothing in this file touches a connection, and nothing in it can.
#
# JSON lines rather than prose so the suite can assert on a parsed field rather
# than on a message substring (research.md §10, derived). JSON.generate also
# escapes a newline inside a string value, so a value a caller controls cannot
# split a line and forge an entry.
module StructuredLog
  module_function

  # `logger` is injectable so a spec can read back exactly what this component
  # wrote, rather than whatever else the stack logged alongside it.
  def emit(correlation_id:, outcome:, logger: Rails.logger, **fields)
    entry = { correlation_id: correlation_id, outcome: outcome }

    # A field that was not given is omitted rather than written as null, so a
    # reader can tell "no reason" from "reason unknown".
    entry.merge!(fields.compact)

    logger.info(JSON.generate(entry))
  end
end
