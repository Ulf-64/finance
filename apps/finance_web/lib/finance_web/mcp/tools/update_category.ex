defmodule FinanceWeb.MCP.Tools.UpdateCategory do
  @moduledoc """
  Renames a transaction category and/or moves it into another category group.
  Only offered to tokens with write access.
  """

  use Anubis.Server.Component,
    type: :tool,
    name: "update_category",
    annotations: %{readOnlyHint: false, destructiveHint: false, idempotentHint: true}

  alias Finance.Transactions
  alias FinanceWeb.MCP.Helpers

  schema do
    field(:category_id, :integer, required: true, description: "Category id from list_categories")
    field(:name, :string, description: "New name, unique per user")

    field(:category_group_id, :integer,
      description: "Group to move the category into (category_group_id from list_categories)"
    )

    field(:remove_from_group, :boolean,
      description: "true moves the category out of any group, to the top level"
    )
  end

  @impl true
  def execute(%{category_id: id} = params, frame) do
    case attrs(params) do
      {:error, message} ->
        Helpers.error(message, frame)

      {:ok, attrs} ->
        case Transactions.update_own_group(Helpers.scope(frame), id, attrs) do
          {:ok, group} ->
            Helpers.reply(
              %{id: group.id, name: group.name, category_group_id: group.category_group_id},
              frame
            )

          {:error, :not_found} ->
            Helpers.error("category #{id} not found", frame)

          {:error, changeset} ->
            Helpers.error(Helpers.changeset_error(changeset), frame)
        end
    end
  end

  defp attrs(params) do
    group =
      cond do
        params[:remove_from_group] && params[:category_group_id] ->
          {:error, "give either category_group_id or remove_from_group, not both"}

        params[:remove_from_group] ->
          %{"category_group_id" => nil}

        params[:category_group_id] ->
          %{"category_group_id" => params[:category_group_id]}

        true ->
          %{}
      end

    name = if params[:name], do: %{"name" => params[:name]}, else: %{}

    case group do
      {:error, _} = error -> error
      group when group == %{} and name == %{} -> {:error, "nothing to change"}
      group -> {:ok, Map.merge(group, name)}
    end
  end
end
