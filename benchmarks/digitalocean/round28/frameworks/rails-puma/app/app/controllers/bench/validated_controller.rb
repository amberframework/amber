module Bench
  # P1: strong parameters permit exactly RequestContract's fields (an unknown key raises, the
  # "no additional properties" rule), the permitted hash builds the ActiveModel record, and the
  # record's validations apply RequestContract's rules. Any failure answers 422.
  class ValidatedController < ApplicationController
    include Acknowledgement

    # The JSON body's keys are the record's attributes; no wrapper key is added.
    wrap_parameters false

    rescue_from ActionController::UnpermittedParameters, ActionController::ParameterMissing do |error|
      render json: { errors: { base: [ error.message ] } }, status: :unprocessable_content
    end

    def create
      input = RequestContract.new(request_contract_params)
      if input.valid?
        render_acknowledgement(request_id: input.request_id, account_id: input.account_id,
                               quantity: input.quantity, active: input.active, tag_count: input.tags.size)
      else
        render json: { errors: input.errors.to_hash }, status: :unprocessable_content
      end
    end

    private
      def request_contract_params
        params.permit(:request_id, :account_id, :email, :quantity, :active, :priority, :note, tags: [])
      end
  end
end
