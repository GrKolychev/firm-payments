Rails.application.routes.draw do
  # The one endpoint. contracts/openapi.yaml: POST /bulk_payments.
  post '/bulk_payments', to: 'bulk_payments#create'
end
