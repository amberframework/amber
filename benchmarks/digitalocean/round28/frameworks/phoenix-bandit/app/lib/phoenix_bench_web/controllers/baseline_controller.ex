defmodule PhoenixBenchWeb.BaselineController do
  use PhoenixBenchWeb, :controller

  alias PhoenixBenchWeb.Acknowledgement

  # The unvalidated JSON route of the Round 27 table (decode only, then the same reply).
  def create(conn, _params) do
    body = conn.body_params
    Acknowledgement.send(conn, body["request_id"], body["account_id"], body["quantity"], body["active"], length(body["tags"]))
  end
end
