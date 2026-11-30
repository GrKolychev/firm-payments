# research.md section 9, FR-018, FR-018b.
#
# One question decides everything here: **had the commit been issued when the
# error arrived?** 503 is permitted only where the platform establishes that
# nothing was written; everything else that is not a decided outcome is 500.
#
# Keeping that in one place is the whole point. The alternative is classifying
# by the shape of an exception message, scattered across rescue clauses, where
# a driver changing its wording silently turns "the money is in doubt" into
# "a retry is safe" or the reverse.
module OutcomeClassifier
  STATUSES = { retry_safe: 503, indeterminate: 500 }.freeze

  # No connection could be obtained, so no commit can have been attempted. The
  # flag is irrelevant: whatever it says, nothing reached the database.
  NO_CONNECTION = [
    ActiveRecord::ConnectionNotEstablished,
    ActiveRecord::ConnectionTimeoutError
  ].freeze

  # The driver has *stated* the transaction did not commit. That is stronger
  # evidence than the flag, so it outranks it.
  #
  # 40P01 appearing here is not a contradiction of FR-016a. FR-016a makes a
  # cycle impossible to form; this exists so that if the lock ordering were ever
  # wrong, a caller would be told a retry is safe rather than told the money is
  # in doubt.
  DEFINITE_ROLLBACK = [
    ActiveRecord::SerializationFailure,  # SQLSTATE 40001
    ActiveRecord::Deadlocked             # SQLSTATE 40P01
  ].freeze

  module_function

  def classify(error, commit_issued:)
    return :retry_safe if NO_CONNECTION.any? { |klass| error.is_a?(klass) }
    return :retry_safe if DEFINITE_ROLLBACK.any? { |klass| error.is_a?(klass) }

    # Everything else turns on the flag alone — including PG::QueryCanceled,
    # which is a statement timeout before the commit and a commit-time timeout
    # after it, and is the same exception class either way.
    commit_issued ? :indeterminate : :retry_safe
  end

  def status_for(classification) = STATUSES.fetch(classification)
end
