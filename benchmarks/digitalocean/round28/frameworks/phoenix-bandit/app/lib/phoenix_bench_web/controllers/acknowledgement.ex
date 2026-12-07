defmodule PhoenixBenchWeb.Acknowledgement do
  @moduledoc """
  The P1 reply: the same JSON bytes as Amber's (keys in the order request_id, account_id,
  quantity, active, tag_count), content type `application/json` with no charset parameter.
  """
  import Plug.Conn

  def send(conn, request_id, account_id, quantity, active, tag_count) do
    body =
      Jason.encode_to_iodata!(%Jason.OrderedObject{
        values: [
          {"request_id", request_id},
          {"account_id", account_id},
          {"quantity", quantity},
          {"active", active},
          {"tag_count", tag_count}
        ]
      })

    conn
    |> put_resp_content_type("application/json", nil)
    |> send_resp(200, body)
  end
end
