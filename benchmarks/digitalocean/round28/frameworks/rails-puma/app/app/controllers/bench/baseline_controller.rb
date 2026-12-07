module Bench
  # The unvalidated JSON route of the Round 27 table (decode only, then the same reply).
  class BaselineController < ApplicationController
    include Acknowledgement

    wrap_parameters false

    def create
      body = request.request_parameters
      render_acknowledgement(request_id: body["request_id"], account_id: body["account_id"],
                             quantity: body["quantity"], active: body["active"], tag_count: body["tags"].size)
    end
  end
end
