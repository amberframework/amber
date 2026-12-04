Rails.application.routes.draw do
  # Round 27's table, as benchmarks/schema_contract_http_server.cr draws it: 1,000 filler routes
  # (GET /bench/filler/N/:id) and the two measured POST endpoints, 1,002 routes in all. The
  # generated `/up` health check route is left out so every framework serves the same table.
  1_000.times do |index|
    get "bench/filler/#{index}/:id", to: "bench/filler#show"
  end
  post "bench/json-decode-only", to: "bench/baseline#create"
  post "bench/validated", to: "bench/validated#create"
end
