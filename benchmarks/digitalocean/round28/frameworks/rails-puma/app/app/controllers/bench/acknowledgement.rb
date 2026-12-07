module Bench
  # The P1 reply: the same JSON bytes as Amber's (keys in the order request_id, account_id,
  # quantity, active, tag_count), content type `application/json` with no charset parameter.
  module Acknowledgement
    private
      def render_acknowledgement(request_id:, account_id:, quantity:, active:, tag_count:)
        render json: { request_id: request_id, account_id: account_id, quantity: quantity,
                       active: active, tag_count: tag_count }, content_type: "application/json"
        response.charset = false # after render, which sets the default charset
      end
  end
end
