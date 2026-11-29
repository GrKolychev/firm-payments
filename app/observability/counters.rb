# FR-011a, FR-018a, Principle V, research.md §10.
#
# An in-process, decision-free counter registry. In-process means per-instance,
# and the service runs as multiple load-balanced instances, so these counts are
# never a total. That is deliberate: aggregating them across instances is not in
# scope, and nothing in this service may need the total.
#
# Principle V permits them only on these terms:
#
#   - `record` returns nil. A recorder that handed back the new value would
#     invite the `if count > n` that makes a counter part of a decision.
#   - there is no lookup for a single reason, only `snapshot`, and it hands out
#     a copy. The suite reads it to prove a reason was recorded; nothing on the
#     decision path reads it at all, which spec/unit/counters_spec.rb asserts by
#     scanning the files rather than by taking this comment's word for it.
module Counters
  # Guarded because a Puma worker serves requests on several threads, and a
  # denial reason must be recorded even when two threads record at once.
  LOCK = Mutex.new

  # Default 0 so a reason never yet seen reads as zero rather than nil.
  COUNTS = Hash.new(0)

  module_function

  def record(reason)
    LOCK.synchronize { COUNTS[reason] += 1 }

    # Deliberately nothing. See the note above.
    nil
  end

  def snapshot
    LOCK.synchronize { COUNTS.dup }
  end

  # For the suite, so one example's counts cannot leak into the next.
  def reset!
    LOCK.synchronize { COUNTS.clear }
  end
end
