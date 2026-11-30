Rails.application.routes.draw do
  # The one endpoint. contracts/openapi.yaml: POST /bulk_payments.
  post '/bulk_payments', to: 'bulk_payments#create'

  # Any other method on the endpoint's path is 405 with `Allow: POST`. Declared
  # after the POST route, so POST still reaches the controller.
  #
  # Path knowledge lives here rather than being duplicated into RawBodyGate
  # (research.md §2): the gate already ignores anything that is not POST on this
  # path, so the two cannot disagree about what the endpoint is.
  match '/bulk_payments', to: 'errors#method_not_allowed', via: :all

  # Everything else is 404, including the root.
  match '/', to: 'errors#not_found', via: :all
  match '/*unmatched', to: 'errors#not_found', via: :all
end
