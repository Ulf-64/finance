defmodule Finance.Recipients do
  @moduledoc """
  The user's recipient list for payment autocomplete.

  Recipients are remembered from sent payments and saved templates, and can be
  edited or deleted manually. Name, IBAN and BIC are stored together so a
  single pick in the payment form can fill all three fields.
  """

  import Ecto.Query, warn: false, except: [update: 3]

  alias Finance.Accounts.Scope
  alias Finance.Recipient
  alias Finance.Repo

  def list(%Scope{} = scope) do
    from(r in Recipient,
      where: r.user_id == ^scope.user.id,
      order_by: [asc: r.name]
    )
    |> Repo.all()
  end

  def get!(%Scope{} = scope, id) do
    Repo.get_by!(Recipient, id: id, user_id: scope.user.id)
  end

  def change(%Recipient{} = recipient, attrs \\ %{}), do: Recipient.changeset(recipient, attrs)

  def create(%Scope{} = scope, attrs) do
    %Recipient{user_id: scope.user.id}
    |> Recipient.changeset(attrs)
    |> Repo.insert()
  end

  def update(%Scope{} = scope, %Recipient{} = recipient, attrs) do
    recipient
    |> get_owned!(scope)
    |> Recipient.changeset(attrs)
    |> Repo.update()
  end

  def delete(%Scope{} = scope, %Recipient{} = recipient) do
    recipient
    |> get_owned!(scope)
    |> Repo.delete()
  end

  @doc """
  Adds a recipient from a payment or template, ignoring duplicates.

  The name and BIC of an existing entry are refreshed when new values are
  available, so renaming a payee in a later payment updates the list.
  """
  def remember(%Scope{} = scope, attrs) do
    attrs = normalize_attrs(attrs)

    with {:ok, iban} <- presence(attrs["iban"]),
         {:ok, name} <- presence(attrs["name"]) do
      iban = normalize_iban(iban)

      case Repo.get_by(Recipient, user_id: scope.user.id, iban: iban) do
        nil ->
          create(scope, Map.merge(attrs, %{"iban" => iban, "name" => name}))

        %Recipient{} = recipient ->
          update(scope, recipient, %{
            "name" => name,
            "iban" => iban,
            "bic" => attrs["bic"] || recipient.bic
          })
      end
    else
      _ -> :ignored
    end
  end

  defp get_owned!(%Recipient{} = recipient, %Scope{} = scope) do
    Repo.get_by!(Recipient, id: recipient.id, user_id: scope.user.id)
  end

  defp normalize_attrs(attrs) do
    %{
      "name" => value(attrs, :name),
      "iban" => value(attrs, :iban),
      "bic" => value(attrs, :bic)
    }
  end

  defp value(attrs, key) when is_map(attrs) do
    Map.get(attrs, to_string(key)) || Map.get(attrs, key)
  end

  defp value(_attrs, _key), do: nil

  defp presence(nil), do: :error
  defp presence(""), do: :error
  defp presence(value) when is_binary(value), do: {:ok, String.trim(value)}

  defp normalize_iban(iban) do
    iban |> String.replace(~r/\s+/, "") |> String.upcase()
  end
end
