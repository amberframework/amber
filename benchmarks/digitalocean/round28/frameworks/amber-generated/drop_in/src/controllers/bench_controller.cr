# The two measured endpoints of Round 28 AC6, dropped into an app exactly as
# `amber new --tls` generated it.
#
# - P0, `GET /bench/filler/:n/:id`: Round 27's filler routes; each replies
#   200 `text/plain` "unused", as the reference server's do.
# - P1, `POST /bench/validated`: the 257-byte JSON body validated against
#   `BenchRequestSchema` (422 when a rule fails), replying 200
#   `application/json` with the acknowledgement below.
class BenchController < ApplicationController
  schema :validated, BenchRequestSchema

  # The P1 reply, in the reference server's field order.
  struct Acknowledgement
    include JSON::Serializable

    getter request_id : String
    getter account_id : String
    getter quantity : Int32
    getter active : Bool
    getter tag_count : Int32

    def initialize(@request_id : String, @account_id : String, @quantity : Int32, @active : Bool, @tag_count : Int32)
    end
  end

  # Raised when a field the schema requires is missing after validation,
  # which the schema's before filter rules out.
  class ValidatedFieldMissing < Exception
  end

  def filler : Nil
    response.content_type = "text/plain"
    response.print "unused"
  end

  def validated : Nil
    input = validated_as(BenchRequestSchema)
    request_id = input.request_id
    account_id = input.account_id
    quantity = input.quantity
    active = input.active
    list_of_tags = input.tags
    unless request_id && account_id && quantity && !active.nil? && list_of_tags
      raise ValidatedFieldMissing.new("BenchRequestSchema passed without a required field")
    end

    response.content_type = "application/json"
    response.print Acknowledgement.new(request_id, account_id, quantity, active, list_of_tags.size).to_json
  end
end
