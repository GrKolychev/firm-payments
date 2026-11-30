require 'rails_helper'

# US4 scenarios 21 and 22, FR-009d, FR-019.
#
# Stage 1 of research.md section 4, the part that belongs to the routing table
# rather than to the gate: path knowledge lives in config/routes.rb and is not
# duplicated into RawBodyGate (research.md section 2).
RSpec.describe 'routing', type: :request do
  describe 'an unrecognised path' do
    it 'is 404' do
      get '/no-such-thing'

      expect(response).to have_http_status(:not_found)
    end

    it 'is 404 for a POST too' do
      post '/no-such-thing', headers: { 'CONTENT_TYPE' => 'application/json' }

      expect(response).to have_http_status(:not_found)
    end

    it 'is 404 for the root path' do
      get '/'

      expect(response).to have_http_status(:not_found)
    end

    it 'is 404 for a path that merely starts like the endpoint' do
      post '/bulk_payments_extra', headers: { 'CONTENT_TYPE' => 'application/json' }

      expect(response).to have_http_status(:not_found)
    end

    it 'has an empty body' do
      get '/no-such-thing'

      expect(response.body).to eq('')
    end

    it 'carries the correlation id (FR-019)' do
      get '/no-such-thing', headers: { 'X-Request-ID' => 'missing-path' }

      expect(response.headers['X-Request-ID']).to eq('missing-path')
    end
  end

  describe 'a method the endpoint does not accept' do
    it 'answers 405 to GET' do
      get '/bulk_payments'

      expect(response).to have_http_status(:method_not_allowed)
    end

    it 'answers 405 to PUT' do
      put '/bulk_payments'

      expect(response).to have_http_status(:method_not_allowed)
    end

    it 'answers 405 to PATCH' do
      patch '/bulk_payments'

      expect(response).to have_http_status(:method_not_allowed)
    end

    it 'answers 405 to DELETE' do
      delete '/bulk_payments'

      expect(response).to have_http_status(:method_not_allowed)
    end

    it 'carries Allow: POST' do
      get '/bulk_payments'

      expect(response.headers['Allow']).to eq('POST')
    end

    it 'has an empty body' do
      get '/bulk_payments'

      expect(response.body).to eq('')
    end

    it 'carries the correlation id (FR-019)' do
      get '/bulk_payments', headers: { 'X-Request-ID' => 'wrong-method' }

      expect(response.headers['X-Request-ID']).to eq('wrong-method')
    end

    it 'answers 405 without regard to the content type' do
      # The method is wrong whatever the body claims to be, and 405 is a
      # transport answer that precedes the gate's content-type check.
      get '/bulk_payments', headers: { 'CONTENT_TYPE' => 'text/plain' }

      expect(response).to have_http_status(:method_not_allowed)
    end

    it 'still accepts POST' do
      post '/bulk_payments', params: '{}', headers: { 'CONTENT_TYPE' => 'application/json' }

      expect(response).not_to have_http_status(:method_not_allowed)
    end
  end

  describe 'neither answer touches the database' do
    it 'issues no SQL for a 404' do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end

      get '/no-such-thing'

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty
    end

    it 'issues no SQL for a 405' do
      queries = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        queries << payload[:sql]
      end

      get '/bulk_payments'

      ActiveSupport::Notifications.unsubscribe(subscriber)
      expect(queries).to be_empty
    end
  end
end
