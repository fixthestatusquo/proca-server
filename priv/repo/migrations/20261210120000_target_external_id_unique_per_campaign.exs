defmodule Proca.Repo.Migrations.TargetExternalIdUniquePerCampaign do
  @moduledoc """
  Target external_id is unique per campaign instead of globally (#501).
  """
  use Ecto.Migration
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute("ALTER TABLE targets ALTER COLUMN campaign_id SET NOT NULL")

    create(unique_index(:targets, [:campaign_id, :external_id], concurrently: true))
    drop(index(:targets, [:external_id], concurrently: true))
    # the new index starts with campaign_id, so it covers this one
    drop(index(:targets, [:campaign_id], concurrently: true))
  end

  def down do
    # fails once the same target external_id is used in two campaigns
    create(index(:targets, [:campaign_id], concurrently: true))
    create(unique_index(:targets, [:external_id], concurrently: true))
    drop(index(:targets, [:campaign_id, :external_id], concurrently: true))

    execute("ALTER TABLE targets ALTER COLUMN campaign_id DROP NOT NULL")
  end
end
