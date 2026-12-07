defmodule PhoenixBenchWeb.Router do
  use Phoenix.Router, helpers: false

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Round 27's table, as benchmarks/schema_contract_http_server.cr draws it: 1,000 filler routes
  # (GET /bench/filler/N/:id) and the two measured POST endpoints, 1,002 routes in all.
  @filler_routes 1_000

  scope "/bench", PhoenixBenchWeb do
    pipe_through :api

    for index <- 0..(@filler_routes - 1) do
      get "/filler/#{index}/:id", FillerController, :show
    end

    post "/json-decode-only", BaselineController, :create
    post "/validated", ValidatedController, :create
  end
end
