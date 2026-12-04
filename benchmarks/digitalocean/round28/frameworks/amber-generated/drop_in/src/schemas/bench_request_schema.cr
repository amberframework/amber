# The P1 request body, with RequestContract's rules from
# benchmarks/schema_contract_http_server.cr (Round 27 and AC1's P1).
class BenchRequestSchema < Amber::Schema::Definition
  content_type "application/json"
  additional_properties false

  field :request_id, String, required: true, min_length: 20, max_length: 40
  field :account_id, String, required: true, format: "uuid"
  field :email, String, required: true, format: "email"
  field :quantity, Int32, required: true, min: 1, max: 100
  field :active, Bool, required: true
  field :priority, Int32, required: true, enum: [1, 2, 3]
  field :tags, Array(String), required: true
  field :note, String, required: true, max_length: 200
end
