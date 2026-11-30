require 'rails_helper'

# US5 scenario 4, FR-018b, research.md section 9.
#
# 503 is the retryable answer, and it is permitted only where the platform
# establishes that nothing was written. The third case below is the one that
# matters most: it is where the `lock_timeout` T008 set finally buys something,
# by turning an indefinite block into an error the classifier can answer.
RSpec.describe 'a failure that definitely wrote nothing', :concurrency do
  PAYER_R = '11111111-1111-4111-8111-111111111111'
  PAYEE_R = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'

  let(:sink) { StringIO.new }

  around do |example|
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(sink)
    Counters.reset!
    example.run
  ensure
    Rails.logger = original
  end

  before do
    ActiveRecord::Base.connection.truncate_tables('payments', 'firms')
    seed_firm(uuid: PAYER_R, balance_cents: 1_000_000, name: 'Payer')
    seed_firm(uuid: PAYEE_R, balance_cents: 0, name: 'Payee')
  end

  def body
    request_body(payer_firm_uuid: PAYER_R, payments: [ [ PAYEE_R, '100' ] ])
  end

  def structured_lines
    sink.string.each_line.filter_map { |l| JSON.parse(l) rescue nil }
      .select { |h| h.is_a?(Hash) && h.key?('outcome') }
  end

  def balances_unchanged?
    balances == { PAYER_R => 1_000_000, PAYEE_R => 0 }
  end

  describe 'no connection could be obtained' do
    before do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::ConnectionNotEstablished)
      @status = submit_through_real_stack(body)
    end

    it 'answers 503, not 500' do
      expect(@status).to eq(503)
    end

    it 'logs the outcome as retry-safe' do
      expect(structured_lines.last['outcome']).to eq('retry_safe')
    end

    it 'advances the retry-safe counter' do
      expect(Counters.snapshot[:retry_safe]).to eq(1)
    end
  end

  describe 'a connection timeout' do
    it 'answers 503' do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::ConnectionTimeoutError)

      expect(submit_through_real_stack(body)).to eq(503)
    end
  end

  describe 'a definite rollback reported by the driver' do
    it 'answers 503 for a serialization failure (SQLSTATE 40001)' do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::SerializationFailure.new('could not serialize access'))

      expect(submit_through_real_stack(body)).to eq(503)
    end

    it 'answers 503 for a detected deadlock (SQLSTATE 40P01)' do
      # FR-016a makes a cycle impossible to form. This exists so that if the
      # lock ordering were ever wrong, a caller would be told a retry is safe
      # rather than told the money is in doubt.
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::Deadlocked.new('deadlock detected'))

      expect(submit_through_real_stack(body)).to eq(503)
    end

    it 'logs it as retry-safe' do
      allow(ActiveRecord::Base).to receive(:transaction)
        .and_raise(ActiveRecord::Deadlocked.new('deadlock detected'))

      submit_through_real_stack(body)

      expect(structured_lines.last['outcome']).to eq('retry_safe')
    end
  end

  # The real one. No stubbing of the error: another transaction genuinely holds
  # the payer's row, and the lock wait is genuinely bounded by the 2s
  # lock_timeout T008 configured.
  describe 'a firm row held under FOR UPDATE by another transaction' do
    # Holds the payer's row until released, on its own connection.
    def hold_payer_row
      released = Queue.new
      holding = Queue.new

      holder = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |connection|
          connection.transaction do
            connection.exec_query(
              'SELECT id FROM firms WHERE lower(uuid) = $1 FOR UPDATE', 'hold',
              [ ActiveRecord::Relation::QueryAttribute.new('u', PAYER_R,
                                                           ActiveRecord::Type::String.new) ]
            )
            holding << :held
            released.pop
          end
        end
      end

      holding.pop
      begin
        yield
      ensure
        released << :go
        holder.join
      end
    end

    it 'is answered rather than waiting indefinitely' do
      status = nil
      elapsed = nil

      hold_payer_row do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        status = submit_through_real_stack(body)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      end

      puts "    [answered #{status} after #{elapsed.round(2)}s; lock_timeout is 2s]"

      expect(status).to be_a(Integer)
      expect(elapsed).to be < 10
    end

    it 'answers 503, because nothing could have been written' do
      status = nil
      hold_payer_row { status = submit_through_real_stack(body) }

      expect(status).to eq(503)
    end

    it 'waits about as long as the lock_timeout and no longer' do
      # This is what T008's values buy. With lock_timeout at PostgreSQL's
      # default of 0 the thread would park forever and the 503 branch would be
      # dead code.
      elapsed = nil
      hold_payer_row do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        submit_through_real_stack(body)
        elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      end

      expect(elapsed).to be >= 1.5
      expect(elapsed).to be < 5
    end

    it 'reaches the classifier as a bounded-wait error, classified by the flag' do
      # Asserted on the error actually handed to the classifier, so the claim is
      # about which branch ran rather than about the status it produced.
      #
      # **research.md section 9 names PG::QueryCanceled for this case and that
      # is not what arrives.** A `lock_timeout` expiry raises
      # PG::LockNotAvailable, wrapped as ActiveRecord::LockWaitTimeout;
      # PG::QueryCanceled is what `statement_timeout` raises. Both fall to the
      # same commit-issued rule, so the classification and the status are
      # unaffected - only the class named in that table is. Recorded in
      # research.md section 9 rather than papered over.
      seen = nil
      allow(OutcomeClassifier).to receive(:classify).and_wrap_original do |original, error, **kwargs|
        seen = error
        original.call(error, **kwargs)
      end

      hold_payer_row { submit_through_real_stack(body) }

      expect(seen).to be_a(ActiveRecord::LockWaitTimeout)
      expect(seen.message).to match(/lock timeout/i)
    end

    it 'classifies it with the commit not yet issued' do
      flag = nil
      allow(OutcomeClassifier).to receive(:classify).and_wrap_original do |original, error, **kwargs|
        flag = kwargs[:commit_issued]
        original.call(error, **kwargs)
      end

      hold_payer_row { submit_through_real_stack(body) }

      expect(flag).to be(false)
    end

    it 'leaves every balance untouched' do
      hold_payer_row { submit_through_real_stack(body) }

      expect(balances_unchanged?).to be(true)
    end

    it 'writes no payment row' do
      hold_payer_row { submit_through_real_stack(body) }

      expect(payment_count).to eq(0)
    end

    it 'says a retry is safe in the log' do
      hold_payer_row { submit_through_real_stack(body) }

      expect(structured_lines.last['outcome']).to eq('retry_safe')
    end
  end

  describe 'a statement timeout is the PG::QueryCanceled case' do
    # The other half of what T008 configured, and the one research.md section 9
    # actually describes. Asserted so the two bounded waits are not confused
    # again: statement_timeout raises PG::QueryCanceled, lock_timeout raises
    # PG::LockNotAvailable, and both are classified by the same flag.
    it 'raises PG::QueryCanceled when a statement outlives statement_timeout' do
      error = nil

      begin
        ActiveRecord::Base.connection.exec_query('SELECT pg_sleep(7)')
      rescue StandardError => e
        error = e
      end

      expect(error).to be_a(ActiveRecord::QueryCanceled)
      expect(error.message).to match(/statement timeout/i)
    end

    it 'is classified retry-safe before the commit is issued' do
      error = ActiveRecord::QueryCanceled.new('PG::QueryCanceled: statement timeout')

      expect(OutcomeClassifier.classify(error, commit_issued: false)).to eq(:retry_safe)
    end
  end

  describe 'the request succeeds once the row is free' do
    it 'is applied when nothing is holding the lock' do
      # Keeps the examples above honest: the 503s are about the held lock, not
      # about a request that could never have worked.
      expect(submit_through_real_stack(body)).to eq(201)
    end
  end
end
