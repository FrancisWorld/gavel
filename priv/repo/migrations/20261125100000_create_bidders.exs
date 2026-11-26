defmodule Gavel.Repo.Migrations.CreateBidders do
  use Ecto.Migration

  def change do
    create table(:bidders, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :name, :string, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create constraint(:bidders, :name_length, check: "char_length(name) BETWEEN 2 AND 40")
  end
end
