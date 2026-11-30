# FR-008, FR-011. The transport end of the five ordered stages of
# research.md section 4.
#
# Stage 1 was settled above this controller, by RawBodyGate: by the time an
# action runs, the content type and the 4 MiB ceiling have already been
# answered. What remains is stages 2 to 5, in order, and the first that produces
# an answer is the response.
#
# This controller never calls `params`. The parameter registry is empty
# (config/application.rb), so parsing is impossible rather than merely avoided,
# and the body is read as the raw bytes the gate captured.
class BulkPaymentsController < ActionController::API
  def create
    read = DocumentReader.read(request.env[RawBodyGate::ENV_RAW_BODY])
    return refuse_as_malformed(read.fault) unless read.ok?

    validation = ContractValidator.validate(read.document)
    return refuse_as_malformed(validation.fault) unless validation.ok?

    # Stage 4: the one business rule needing no stored data. Still no connection
    # has been checked out at this point.
    request_only_reason = BusinessRules.request_only_denial(validation.validated)
    return deny_here(request_only_reason) if request_only_reason

    # Stage 5 and the writes, inside the one transaction.
    outcome = BulkPaymentService.call(
      validation.validated,
      correlation_id: request.env[CorrelationId::ENV_ID]
    )

    return accept if outcome.applied?
    return fail_with(outcome) if outcome.failed?

    deny
  end

  private

  # FR-008, FR-011. An empty acknowledgement: no batch_id, no firms.id, no
  # payments.id, no count of rows written. The route from a caller's report back
  # to its rows is the log, not the response.
  def accept
    head :created
  end

  # FR-011. Bare, always, whatever the reason. There is no authentication on
  # this endpoint, so any reason in a response would be readable by an
  # unauthenticated caller and would become a probe channel for which firms
  # exist and what they hold. The reason goes to the log and nowhere else.
  #
  # Used for a denial the service already recorded, so nothing is logged twice:
  # research.md §10 allows one line per request, not two.
  def deny
    head :unprocessable_content
  end

  # A stage-4 denial never reaches the service, so this is the only place its
  # reason can be recorded (FR-011a). There is no batch_id: none was generated,
  # because no transaction was opened.
  def deny_here(reason)
    StructuredLog.emit(
      correlation_id: request.env[CorrelationId::ENV_ID],
      outcome: 'denied',
      reason: reason.to_s
    )
    Counters.record(reason)

    deny
  end

  # FR-018, FR-018b. Both are empty-bodied, and which one it is was decided by
  # OutcomeClassifier from the commit-issued flag — never here, and never from
  # the shape of an exception.
  def fail_with(outcome)
    head OutcomeClassifier.status_for(outcome.status)
  end

  # contracts/openapi.yaml `BadRequest`: exactly `error`, `field` and `rule`,
  # and nothing else.
  #
  # This is the one refusal that names the problem, and it may do so because
  # what the contract defines is public — naming a mismatch against it discloses
  # nothing about stored data, which is the test FR-009a sets for a 400.
  #
  # `fault.to_h` carries the code, the path and the rule in prose. It never
  # carries the submitted value: an echo would put caller input back on the wire
  # and, worse, would start disclosing the contents of requests the platform
  # refused.
  def refuse_as_malformed(fault)
    # research.md §10 allows one log line per request, and FR-019 puts the
    # correlation id on every line. A 400 is a request like any other, so it
    # gets its line — without it, the one refusal class a caller can actually
    # diagnose was the only one an operator could not.
    #
    # The error code is recorded as the reason. Unlike a denial reason this
    # discloses nothing new: it is already in the response body, because what
    # the contract defines is public.
    StructuredLog.emit(
      correlation_id: request.env[CorrelationId::ENV_ID],
      outcome: 'rejected',
      reason: fault.error
    )
    Counters.record(:"rejected_#{fault.error}")

    render json: fault.to_h, status: :bad_request
  end
end
