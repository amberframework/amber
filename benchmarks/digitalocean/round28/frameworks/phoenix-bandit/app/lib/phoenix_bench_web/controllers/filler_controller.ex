defmodule PhoenixBenchWeb.FillerController do
  use PhoenixBenchWeb, :controller

  # P0: the filler routes answer as Amber's do (200, text/plain, "unused").
  def show(conn, _params) do
    conn
    |> put_resp_content_type("text/plain", nil)
    |> send_resp(200, "unused")
  end
end
