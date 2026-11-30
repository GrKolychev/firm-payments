require_relative "boot"

require "rails"
# Only the frameworks this feature uses. Active Record provides migrations, the
# connection pool and the test harness; statements that move money are handwritten
# SQL (research.md §8). No mailer, job, cable, storage, mailbox or text railtie.
require "active_record/railtie"
require "action_controller/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module FirmPayments
  class Application < Rails::Application
    config.load_defaults 8.1

    # Only loads a smaller set of middleware suitable for API only apps.
    # This is also what keeps every body parser and decompressor out of the
    # assembled stack: asserted against the real stack by
    # spec/requests/middleware_stack_spec.rb, not taken from this comment.
    config.api_only = true

    # research.md §2. Parameter parsing in Rails is lazy — it happens when
    # `params` is first touched — so emptying the registry removes the
    # possibility rather than merely the habit. FR-009b forbids any caller input
    # from producing a 500, and a framework parser that raises where the
    # application does not rescue is exactly how that guarantee is lost, so the
    # parser is removed rather than wrapped. The controller never calls `params`.
    ActionDispatch::Request.parameter_parsers = {}

    # FR-011 / SC-008. Rack::Runtime writes an `X-Runtime` header carrying the
    # request's duration to six decimal places, and the five denial reasons take
    # measurably different times — a self-payment is refused without touching
    # the database, while an insufficient-funds denial first locks rows. Observed
    # at 0.0016 against 0.0827 in one run. On an endpoint with no
    # authentication that header is a probe channel for which firms exist and
    # what they hold, so it is removed rather than tolerated.
    #
    # This does not make the timing itself unobservable — a caller owns its own
    # clock — but the platform does not need to volunteer a precise measurement.
    config.middleware.delete Rack::Runtime

    # At the very top of the stack, so every response carries the correlation
    # id — including the ones the framework generates (FR-019, research.md §2).
    #
    # Done from an initializer rather than straight from this class body because
    # `app/middleware` is autoloaded: naming the constant here would resolve it
    # before Zeitwerk is set up, and Rails 8.1 no longer accepts a middleware
    # named as a string. Anchored between :setup_main_autoloader and
    # :build_middleware_stack, the two Finisher initializers that make the
    # constant resolvable and then freeze the stack.
    initializer 'firm_payments.correlation_id',
                after: :setup_main_autoloader,
                before: :build_middleware_stack do |app|
      app.config.middleware.insert_before 0, CorrelationId

      # Directly beneath it: the transport gate settles content type and size
      # and captures the body as raw bytes, before anything else sees the
      # request (research.md §2).
      app.config.middleware.insert_after CorrelationId, RawBodyGate
    end
  end
end
