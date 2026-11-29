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
    config.api_only = true
  end
end
