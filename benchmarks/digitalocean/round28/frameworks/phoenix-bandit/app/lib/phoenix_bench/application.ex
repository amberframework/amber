defmodule PhoenixBench.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    Supervisor.start_link([PhoenixBenchWeb.Endpoint], strategy: :one_for_one, name: PhoenixBench.Supervisor)
  end

  @impl true
  def config_change(changed, _new, removed) do
    PhoenixBenchWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
