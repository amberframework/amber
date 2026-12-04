defmodule PhoenixBenchWeb.ValidatedController do
  use PhoenixBenchWeb, :controller

  alias PhoenixBench.RequestContract
  alias PhoenixBenchWeb.Acknowledgement

  # P1: the body is decoded into an Ecto embedded schema through a changeset that applies
  # RequestContract's rules; any failure answers 422.
  def create(conn, _params) do
    case RequestContract.cast_and_validate(conn.body_params) do
      {:ok, input} ->
        Acknowledgement.send(conn, input.request_id, input.account_id, input.quantity, input.active, length(input.tags))

      {:error, changeset} ->
        errors = Ecto.Changeset.traverse_errors(changeset, fn {message, _opts} -> message end)

        conn
        |> put_resp_content_type("application/json", nil)
        |> send_resp(422, Jason.encode_to_iodata!(%{errors: errors}))
    end
  end
end
