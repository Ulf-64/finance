defmodule Finance.PaymentTemplates do
  @moduledoc """
  Payment templates and their groups, modelled on MoneyMoney's
  `template_groups`: a template holds everything of a transfer except the
  sender account, so it can be reused from any payable account.
  """

  import Ecto.Query, warn: false, except: [update: 3]

  alias Finance.Accounts.Scope
  alias Finance.Payments.PaymentTemplate
  alias Finance.Payments.PaymentTemplateGroup
  alias Finance.Recipients
  alias Finance.Repo

  ## Templates

  def list(%Scope{} = scope) do
    from(t in PaymentTemplate,
      where: t.user_id == ^scope.user.id,
      order_by: [asc: t.name],
      preload: [:group]
    )
    |> Repo.all()
  end

  def get!(%Scope{} = scope, id) do
    PaymentTemplate
    |> where(user_id: ^scope.user.id, id: ^id)
    |> preload(:group)
    |> Repo.one!()
  end

  def change(%PaymentTemplate{} = template, attrs \\ %{}),
    do: PaymentTemplate.changeset(template, attrs)

  def create(%Scope{} = scope, attrs) do
    %PaymentTemplate{user_id: scope.user.id}
    |> PaymentTemplate.changeset(attrs)
    |> validate_own_group(scope)
    |> Repo.insert()
    |> tap_remember_recipient(scope)
  end

  def update(%Scope{} = scope, %PaymentTemplate{} = template, attrs) do
    template
    |> get_owned!(scope)
    |> PaymentTemplate.changeset(attrs)
    |> validate_own_group(scope)
    |> Repo.update()
    |> tap_remember_recipient(scope)
  end

  def delete(%Scope{} = scope, %PaymentTemplate{} = template) do
    template
    |> get_owned!(scope)
    |> Repo.delete()
  end

  defp get_owned!(%PaymentTemplate{} = template, %Scope{} = scope) do
    Repo.get_by!(PaymentTemplate, id: template.id, user_id: scope.user.id)
  end

  # `group_id` comes from the form, so it must name one of the user's groups.
  defp validate_own_group(changeset, %Scope{} = scope) do
    Ecto.Changeset.validate_change(changeset, :group_id, fn :group_id, group_id ->
      if Repo.exists?(
           from(g in PaymentTemplateGroup,
             where: g.id == ^group_id and g.user_id == ^scope.user.id
           )
         ),
         do: [],
         else: [group_id: "ist keine eigene Gruppe"]
    end)
  end

  defp tap_remember_recipient({:ok, template} = result, scope) do
    _ =
      Recipients.remember(scope, %{
        "name" => template.creditor_name,
        "iban" => template.creditor_iban,
        "bic" => template.creditor_bic
      })

    result
  end

  defp tap_remember_recipient(result, _scope), do: result

  ## Groups

  def list_groups(%Scope{} = scope) do
    from(g in PaymentTemplateGroup,
      where: g.user_id == ^scope.user.id,
      order_by: [asc: g.name]
    )
    |> Repo.all()
  end

  def get_group!(%Scope{} = scope, id) do
    Repo.get_by!(PaymentTemplateGroup, id: id, user_id: scope.user.id)
  end

  def change_group(%PaymentTemplateGroup{} = group, attrs \\ %{}),
    do: PaymentTemplateGroup.changeset(group, attrs)

  def create_group(%Scope{} = scope, attrs) do
    %PaymentTemplateGroup{user_id: scope.user.id}
    |> PaymentTemplateGroup.changeset(attrs)
    |> Repo.insert()
  end

  def update_group(%Scope{} = scope, %PaymentTemplateGroup{} = group, attrs) do
    group
    |> get_group_owned!(scope)
    |> PaymentTemplateGroup.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Deletes a group. Its templates survive and move to the ungrouped list.
  """
  def delete_group(%Scope{} = scope, %PaymentTemplateGroup{} = group) do
    group = get_group_owned!(group, scope)

    from(t in PaymentTemplate,
      where: t.user_id == ^scope.user.id and t.group_id == ^group.id
    )
    |> Repo.update_all(set: [group_id: nil])

    Repo.delete(group)
  end

  defp get_group_owned!(%PaymentTemplateGroup{} = group, %Scope{} = scope) do
    Repo.get_by!(PaymentTemplateGroup, id: group.id, user_id: scope.user.id)
  end
end
