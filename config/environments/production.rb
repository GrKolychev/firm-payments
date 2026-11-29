require "active_support/core_ext/integer/time"

Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = false
  config.cache_store = :null_store

  # JSON log lines go to STDOUT (research.md §10, FR-018a).
  config.logger = ActiveSupport::Logger.new(STDOUT)

  config.active_support.report_deprecations = false
end
