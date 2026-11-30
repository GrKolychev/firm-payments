# US4 scenarios 21 and 22. Both answers are empty-bodied, like every status in
# contracts/openapi.yaml except 400.
#
# The correlation id is not set here: CorrelationId sits at the top of the stack
# and writes it on the way out, so these responses carry it without this
# controller knowing it exists (FR-019).
class ErrorsController < ActionController::API
  def method_not_allowed
    # contracts/openapi.yaml makes the header required on a 405, with the
    # constant value POST.
    response.set_header('Allow', 'POST')

    head :method_not_allowed
  end

  def not_found
    head :not_found
  end
end
