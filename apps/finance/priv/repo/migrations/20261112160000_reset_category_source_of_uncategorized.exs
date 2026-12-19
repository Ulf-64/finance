defmodule Finance.Repo.Migrations.ResetCategorySourceOfUncategorized do
  use Ecto.Migration

  # Until now, clearing a category reset its source to NULL, so a booking
  # without a category but with a source can only stem from a deleted
  # category (FK nilify). From now on `group_id IS NULL` with source "manual"
  # means "cleared on purpose" — reset the leftovers so classification picks
  # them up again.
  def up do
    execute "UPDATE transactions SET category_source = NULL WHERE group_id IS NULL"
  end

  def down, do: :ok
end
