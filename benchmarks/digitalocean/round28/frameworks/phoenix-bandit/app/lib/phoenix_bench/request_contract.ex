defmodule PhoenixBench.RequestContract do
  @moduledoc """
  The P1 request as an Ecto embedded schema: the same fields and rules as Amber's
  `RequestContract` in benchmarks/schema_contract_http_server.cr (lengths, uuid, email,
  quantity 1..100, priority in 1/2/3, every field required, no additional properties).
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key false
  embedded_schema do
    field :request_id, :string
    field :account_id, :string
    field :email, :string
    field :quantity, :integer
    field :active, :boolean
    field :priority, :integer
    field :tags, {:array, :string}
    field :note, :string
  end

  @fields [:request_id, :account_id, :email, :quantity, :active, :priority, :tags, :note]
  @field_names Enum.map(@fields, &Atom.to_string/1)
  # Crystal's UUID.new accepts the hyphenated form, 32 bare hex digits, and the urn:uuid: prefix.
  @uuid ~r/\A(?:urn:uuid:)?(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})\z/
  # Amber's loose email: one @, no whitespace, and a dot with text on both sides after the @.
  @email ~r/\A[^@\s]+@[^@\s]+\.[^@\s]+\z/

  @doc "Casts and validates *params*; returns `{:ok, %RequestContract{}}` or `{:error, changeset}`."
  def cast_and_validate(params) when is_map(params) do
    %__MODULE__{}
    |> cast(params, @fields, empty_values: [])
    |> validate_required(@fields, trim: false)
    |> validate_length(:request_id, min: 20, max: 40)
    |> validate_format(:account_id, @uuid)
    |> validate_format(:email, @email)
    |> validate_number(:quantity, greater_than_or_equal_to: 1, less_than_or_equal_to: 100)
    |> validate_inclusion(:priority, [1, 2, 3])
    |> validate_length(:note, max: 200)
    |> refuse_additional_properties(params)
    |> apply_action(:validate)
  end

  defp refuse_additional_properties(changeset, params) do
    case Map.keys(params) -- @field_names do
      [] -> changeset
      extra -> add_error(changeset, :base, "additional properties: #{Enum.join(extra, ", ")}")
    end
  end
end
