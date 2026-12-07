# Round 28 AC6 routes, drawn before config/routes.cr (the config files load in
# name order), so the static block's `get "/*"` stays last. P0's filler routes
# take the generated app's `lean_read` pipeline and P1 its `api` pipeline,
# where the generated routes.cr says public reads and API routes belong.
Amber::Server.configure do
  routes :lean_read do
    {% for index in 0...1000 %}
      get "/bench/filler/{{index}}/:id", BenchController, :filler
    {% end %}
  end

  routes :api do
    post "/bench/validated", BenchController, :validated
  end
end
