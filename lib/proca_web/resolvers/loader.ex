defmodule ProcaWeb.Resolvers.Loader do
  @moduledoc """
  middleware Loader, :campaign, by: [name: :campaign_name, :id]

  `scope: [campaign_id: [:external_id]]` narrows the lookup with the
  campaign_id argument when it is given, and requires it when the record is
  looked up by external_id (unique only within a campaign).
  """
  @behaviour Absinthe.Middleware
  alias Absinthe.Resolution
  alias ProcaWeb.Error

  @impl true
  def call(r = %Resolution{state: :resolved}, _), do: r

  @impl true
  def call(resolution, [type | kw]) do
    {by_fields, kw} = Keyword.pop(kw, :by, [:id])
    {scope, other_criteria} = Keyword.pop(kw, :scope, [])

    by_args =
      by_fields
      |> Enum.map(fn
        f when is_atom(f) -> {f, f}
        {f, a} when is_atom(f) and is_atom(a) -> {a, f}
      end)
      |> Enum.into(%{})

    given_ids = Map.take(resolution.arguments, Map.keys(by_args))

    with 1 <- map_size(given_ids),
         {arg, val} = Enum.at(given_ids, 0),
         {:ok, scope_criteria} <- scope_criteria(scope, arg, resolution.arguments) do
      field = by_args[arg]

      case get(type, field, val, scope_criteria ++ other_criteria) do
        nil ->
          Resolution.put_result(
            resolution,
            {:error,
             %Error{
               code: "not_found",
               message: "Entity not found"
             }}
          )

        record ->
          %{resolution | context: Map.put(resolution.context, type, record)}
      end
    else
      {:error, message} ->
        Resolution.put_result(resolution, {:error, %Error{code: "bad_arg", message: message}})

      _ ->
        Resolution.put_result(
          resolution,
          {:error,
           %Error{
             code: "bad_arg",
             message: "Provide exactly one identifier argument"
           }}
        )
    end
  end

  # each scope arg is used as a filter when given, and is required when looking
  # up by one of the identifiers listed for it
  defp scope_criteria(scope, by_arg, args) do
    Enum.reduce_while(scope, {:ok, []}, fn {scope_arg, required_for}, {:ok, acc} ->
      required = if by_arg in required_for, do: by_arg
      scope_criterion(Map.fetch(args, scope_arg), scope_arg, required, acc)
    end)
  end

  defp scope_criterion({:ok, val}, scope_arg, _required, acc),
    do: {:cont, {:ok, [{scope_arg, val} | acc]}}

  # required: the identifier that needs this scope arg, or nil
  defp scope_criterion(:error, _scope_arg, nil, acc), do: {:cont, {:ok, acc}}

  defp scope_criterion(:error, scope_arg, by_arg, _acc),
    do: {:halt, {:error, "#{by_arg} requires #{scope_arg}"}}

  defp get(type, field, val, criteria) do
    schema(type).one([{field, val}] ++ criteria)
  end

  defp schema(:campaign), do: Proca.Campaign
  defp schema(:org), do: Proca.Org
  defp schema(:action_page), do: Proca.ActionPage
  defp schema(:target), do: Proca.Target
end
