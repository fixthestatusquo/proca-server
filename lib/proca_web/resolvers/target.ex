defmodule ProcaWeb.Resolvers.Target do
  @moduledoc """
  Resolvers for target CRUD: single target update, and the bulk upsert with the
  outdated targets handling.
  """
  alias Ecto.Multi
  alias Proca.Target
  alias Proca.TargetEmail
  alias ProcaWeb.Helper

  import Ecto.Query
  import Ecto.Changeset
  alias Proca.Repo

  def return_from_context(_, _, %{context: %{target: t}}) do
    {:ok, t}
  end

  def update_target(_, %{input: attrs}, %{context: %{target: target}}) do
    chset =
      Target.upsert_one(
        Map.put(attrs, :external_id, target.external_id),
        %{target.external_id => target},
        :merge
      )

    case Repo.insert_or_update(chset) do
      {:ok, updated} -> {:ok, updated}
      {:error, error} -> {:error, Helper.format_errors(error)}
    end
  end

  def upsert_targets(_p, %{targets: targets, campaign_id: campaign_id} = params, _) do
    outdated_targets = Map.get(params, :outdated_targets, :keep)

    result =
      Multi.new()
      |> upsert_all(targets, campaign_id)
      |> delete_rest(campaign_id, outdated_targets)
      |> Proca.Repo.transaction(timeout: 120_000)

    case result do
      {:ok, records} ->
        {:ok, pick_targets(records)}

      {:error, {:target, ext_id}, error, _} ->
        target_idx = Enum.find_index(targets, fn %{external_id: eid} -> eid == ext_id end)
        {:error, Helper.format_errors(error, [target_idx, "targets"])}

      {:error, :delete_rest, error, _} ->
        {:error, Helper.format_errors(error, [get_field(error, :id), "targets"])}
    end
  end

  defp pick_targets(result) when is_map(result) do
    Map.values(result)
    |> Enum.filter(fn
      %Target{} -> true
      _ -> false
    end)
  end

  def delete_rest(multi, _campaign_id, :keep), do: multi

  def delete_rest(multi, campaign_id, :disable) do
    multi
    |> Multi.run(:delete_rest, fn repo, targets ->
      ext_ids = for {:target, ex_id} <- Map.keys(targets), do: ex_id

      from(t in Target,
        where: t.campaign_id == ^campaign_id and t.external_id not in ^ext_ids,
        preload: [:emails]
      )
      |> repo.all()
      |> Enum.flat_map(& &1.emails)
      |> Enum.filter(&(&1.email_status in [:none, :active]))
      |> Enum.map(&TargetEmail.changeset(&1, %{email_status: :inactive}))
      |> run_all(repo, fn repo, chset -> repo.update(chset) end)
    end)
  end

  def delete_rest(multi, campaign_id, :delete) do
    multi
    |> Multi.run(:delete_rest, fn repo, targets ->
      ext_ids = for {:target, ex_id} <- Map.keys(targets), do: ex_id

      from(t in Target, where: t.campaign_id == ^campaign_id and t.external_id not in ^ext_ids)
      |> repo.all()
      |> Enum.map(&Target.deleteset/1)
      |> run_all(repo, fn repo, tar -> repo.delete(tar) end)
    end)
  end

  # Runs fun on every element, counting successes. Stops and returns the first error.
  defp run_all([], _repo, _fun), do: {:ok, 0}

  defp run_all([item | rest], repo, fun) do
    case fun.(repo, item) do
      {:ok, _} -> count(run_all(rest, repo, fun))
      error -> error
    end
  end

  defp count({:ok, n}), do: {:ok, n + 1}
  defp count(error), do: error

  # Upserts targets given in `targets` list of attributes, for `campaign_id`
  # For each target calls Target.upsert()
  defp upsert_all(multi, targets, campaign_id) do
    targets
    |> Enum.map(&Map.put(&1, :campaign_id, campaign_id))
    |> Target.upsert()
    |> Enum.reduce(multi, fn chset, multi ->
      Multi.insert_or_update(multi, {:target, get_field(chset, :external_id)}, chset)
    end)
  end
end
