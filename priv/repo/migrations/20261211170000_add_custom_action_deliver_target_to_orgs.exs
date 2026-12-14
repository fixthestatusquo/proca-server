defmodule Proca.Repo.Migrations.AddCustomActionDeliverTargetToOrgs do
  use Ecto.Migration

  def change do
    alter table(:orgs) do
      add(:custom_action_deliver_target, :boolean, default: false, null: false)
    end
  end
end
