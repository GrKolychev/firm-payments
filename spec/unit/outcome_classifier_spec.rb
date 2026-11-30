require 'rails_helper'

# research.md section 9's table, exactly. FR-018, FR-018b.
#
# The distinction lives in one place rather than in the shape of an exception
# message, and it turns on one fact: had the commit been issued when the error
# arrived? 503 is only permitted where the platform **establishes** that nothing
# was written. Everything else that is not a decided outcome is 500.
RSpec.describe OutcomeClassifier do
  def classify(error, commit_issued:)
    described_class.classify(error, commit_issued: commit_issued)
  end

  describe 'no connection could be obtained — 503' do
    [ ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionTimeoutError ].each do |klass|
      it "classifies #{klass} as retry-safe" do
        # Nothing can have been written, so a retry is safe (FR-018b).
        expect(classify(klass.new, commit_issued: false)).to eq(:retry_safe)
      end

      it "classifies #{klass} as retry-safe even if the flag was somehow set" do
        # No connection means no commit, whatever the flag says.
        expect(classify(klass.new, commit_issued: true)).to eq(:retry_safe)
      end
    end
  end

  describe 'a definite rollback reported by the driver — 503' do
    it 'classifies a serialization failure (SQLSTATE 40001) as retry-safe' do
      expect(classify(ActiveRecord::SerializationFailure.new, commit_issued: false))
        .to eq(:retry_safe)
    end

    it 'classifies a detected deadlock (SQLSTATE 40P01) as retry-safe' do
      # 40P01 appearing here is not a contradiction of FR-016a. FR-016a makes a
      # cycle impossible to form; this row exists so that if the lock ordering
      # were ever wrong, the caller would be told a retry is safe rather than
      # told the money is in doubt.
      expect(classify(ActiveRecord::Deadlocked.new, commit_issued: false)).to eq(:retry_safe)
    end

    it 'classifies a serialization failure as retry-safe even once the commit was issued' do
      # The database has *stated* the transaction did not commit. That is
      # stronger evidence than the flag.
      expect(classify(ActiveRecord::SerializationFailure.new, commit_issued: true))
        .to eq(:retry_safe)
    end

    it 'classifies a detected deadlock as retry-safe even once the commit was issued' do
      expect(classify(ActiveRecord::Deadlocked.new, commit_issued: true)).to eq(:retry_safe)
    end
  end

  describe 'any error raised before the commit was issued — 503' do
    it 'classifies a plain statement error as retry-safe' do
      expect(classify(ActiveRecord::StatementInvalid.new('boom'), commit_issued: false))
        .to eq(:retry_safe)
    end

    it 'classifies a lost connection as retry-safe' do
      expect(classify(ActiveRecord::StatementInvalid.new('PG::UnableToSend'), commit_issued: false))
        .to eq(:retry_safe)
    end

    it 'classifies an unrecognised error as retry-safe' do
      expect(classify(StandardError.new('something else'), commit_issued: false))
        .to eq(:retry_safe)
    end
  end

  describe 'an error once the commit was issued and not definitively rolled back — 500' do
    it 'classifies a lost connection as indeterminate' do
      # PG::UnableToSend at commit time: the commit may or may not have
      # reached the server. This is the one thing 500 means (FR-018).
      expect(classify(ActiveRecord::StatementInvalid.new('PG::UnableToSend'), commit_issued: true))
        .to eq(:indeterminate)
    end

    it 'classifies a bad connection as indeterminate' do
      expect(classify(ActiveRecord::StatementInvalid.new('PG::ConnectionBad'), commit_issued: true))
        .to eq(:indeterminate)
    end

    it 'classifies an ambiguous driver error as indeterminate' do
      expect(classify(ActiveRecord::StatementInvalid.new('something ambiguous'), commit_issued: true))
        .to eq(:indeterminate)
    end

    it 'classifies an unrecognised error as indeterminate' do
      expect(classify(StandardError.new('unknown'), commit_issued: true)).to eq(:indeterminate)
    end
  end

  describe 'PG::QueryCanceled is classified by the flag, on both sides of it' do
    # research.md section 9, derived: the specification names "the commit times
    # out" as a 500 case but does not name a statement timeout earlier in the
    # transaction. The flag answers both by the same rule.
    let(:query_canceled) { ActiveRecord::QueryCanceled.new('PG::QueryCanceled: canceling statement') }

    it 'is retry-safe before the commit is issued' do
      # A statement timeout mid-transaction: nothing was committed.
      expect(classify(query_canceled, commit_issued: false)).to eq(:retry_safe)
    end

    it 'is indeterminate once the commit is issued' do
      # A commit-time timeout: the commit may have landed.
      expect(classify(query_canceled, commit_issued: true)).to eq(:indeterminate)
    end

    it 'is the same class in both cases, so only the flag distinguishes them' do
      # The point of the design: the answer does not come from the exception's
      # class or its message.
      before = classify(query_canceled, commit_issued: false)
      after = classify(query_canceled, commit_issued: true)

      expect(before).not_to eq(after)
    end
  end

  describe 'the flag is what decides, not the message' do
    it 'gives two different answers for one identical error object' do
      error = ActiveRecord::StatementInvalid.new('identical message')

      expect(classify(error, commit_issued: false)).to eq(:retry_safe)
      expect(classify(error, commit_issued: true)).to eq(:indeterminate)
    end
  end

  describe 'the statuses the classifications map to' do
    it 'maps retry-safe to 503' do
      expect(described_class::STATUSES[:retry_safe]).to eq(503)
    end

    it 'maps indeterminate to 500' do
      expect(described_class::STATUSES[:indeterminate]).to eq(500)
    end
  end
end
