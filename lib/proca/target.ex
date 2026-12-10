defmodule Proca.Target do
  @moduledoc """
  Target represents a target of a campaign, and contains information about the Target

  ## Emails: sync vs merge

  `upsertTargets` (sync, `upsert_one/3` with `:sync`) treats the email list as
  the full truth for each target it contains:

  | email       | currently                         | after the sync                 |
  |-------------|-----------------------------------|--------------------------------|
  | listed, new | -                                 | the status given, or `NONE`    |
  | listed      | `INACTIVE`                        | the status given, or `NONE`    |
  | listed      | `BOUNCE`/`BLOCKED`/`SPAM`/`UNSUB` | unchanged                      |
  | listed      | other                             | the status given, or unchanged |
  | not listed  | `NONE`/`ACTIVE`                   | `INACTIVE`                     |
  | not listed  | other                             | unchanged                      |

  Rows are never deleted. A target sent without `emails` keeps its emails.

  `updateTarget` (merge, `:merge`) changes only the listed emails and can set
  any status, so an admin can reactivate a bounced address by hand.

  When they disagree, the sync wins: if an address retired with `updateTarget`
  is still in the list sent to `upsertTargets`, the next sync makes it `NONE`
  again. Remove it from the source list too.
  """

  use Ecto.Schema
  use Proca.Schema, module: __MODULE__
  alias Proca.{Repo, Target, TargetEmail}
  import Ecto.Changeset
  import Ecto.Query
  import Proca.Validations, only: [validate_flat_map: 2]
  import Logger

  @primary_key {:id, Ecto.UUID, autogenerate: true}

  schema "targets" do
    field :name, :string
    field :external_id, :string
    field :area, :string
    field :locale, :string
    field :fields, :map, default: %{}

    belongs_to :campaign, Proca.Campaign
    has_many :emails, Proca.TargetEmail, on_replace: :delete
    has_many :messages, Proca.Action.Message

    timestamps()
  end

  @doc false
  def changeset(target, attrs) do
    target
    |> cast(attrs, [:name, :locale, :campaign_id, :fields, :area, :external_id])
    |> validate_required([:name, :external_id])
    |> validate_flat_map(:fields)
    |> unique_constraint(:external_id,
      name: :targets_campaign_id_external_id_index,
      message: "already used in this campaign"
    )
    |> validate_format(:locale, ~r/^[a-z]{2}(_[A-Z]{2})?$/)
    |> check_constraint(:fields, name: :max_fields_size, message: "should be at most 5KB")
  end

  def deleteset(target) do
    target
    |> change()
    |> foreign_key_constraint(
      :messages,
      name: :messages_target_id_fkey,
      message: "has messages"
    )
  end

  def all(query, [{:external_id, external_id} | kw]) do
    import Ecto.Query, only: [where: 3]

    query
    |> where([t], t.external_id == ^external_id)
    |> all(kw)
  end

  def all(query, [{:external_ids, external_ids} | kw]) do
    import Ecto.Query, only: [where: 3]

    query
    |> where([t], t.external_id in ^external_ids)
    |> all(kw)
  end

  def all(query, [{:name, name} | kw]) do
    import Ecto.Query

    query
    |> where([t], t.name == ^name)
    |> all(kw)
  end

  def all(query, [{:campaign_id, campaign_id} | kw]) do
    import Ecto.Query, only: [where: 3]

    query
    |> where([t], t.campaign_id == ^campaign_id)
    |> all(kw)
  end

  def all(query, [{:campaign, c} | kw]) do
    import Ecto.Query

    query
    |> where([t], t.campaign_id == ^c.id)
    |> all(kw)
  end

  # external_id is unique per campaign, so existing targets are looked up in
  # campaign_id only: a target of another campaign is never matched
  def upsert(input, campaign_id) when is_list(input) do
    ids = get_in(input, [Access.all(), :external_id])
    records = all(campaign_id: campaign_id, external_ids: ids, preload: [:emails, :campaign])

    records_map =
      for rec <- records, into: %{} do
        {rec.external_id, rec}
      end

    Enum.map(input, &upsert_one(Map.put(&1, :campaign_id, campaign_id), records_map))
  end

  # mode: :sync (upsertTargets) or :merge (updateTarget), see moduledoc
  def upsert_one(input, records_by_external_id, mode \\ :sync) when mode in [:sync, :merge] do
    record = records_by_external_id[input[:external_id]] || %Target{emails: [], campaign: nil}

    change = Target.changeset(record, input)

    case input[:emails] do
      nil -> change
      emails -> put_assoc(change, :emails, merge_emails(record.emails, emails, mode))
    end
  end

  # do not undo statuses set by delivery feedback;
  @feedback_statuses [:bounce, :blocked, :spam, :unsub]

  defp merge_emails(existing, input, mode) do
    updated =
      for attrs <- input do
        case Enum.find(existing, &(normalize(&1.email) == normalize(attrs.email))) do
          %TargetEmail{} = te -> TargetEmail.changeset(te, listed_attrs(te, attrs, mode))
          nil -> TargetEmail.changeset(%TargetEmail{}, attrs)
        end
      end

    addresses = for attrs <- input, do: normalize(attrs.email)

    kept =
      for te <- existing, normalize(te.email) not in addresses do
        if mode == :sync and te.email_status in [:none, :active],
          do: TargetEmail.changeset(te, %{email_status: :inactive}),
          else: te
      end

    kept ++ updated
  end

  defp listed_attrs(%TargetEmail{email_status: status}, attrs, :sync)
       when status in @feedback_statuses,
       do: Map.delete(attrs, :email_status)

  defp listed_attrs(%TargetEmail{email_status: :inactive}, attrs, :sync),
    do: Map.put_new(attrs, :email_status, :none)

  defp listed_attrs(_te, attrs, _mode), do: attrs

  defp normalize(email), do: email |> String.downcase() |> String.trim()

  # ponytail: disable on the FIRST soft bounce for now - Mailjet reputation is at
  # risk (30% soft bounce rate); raise the threshold once the rate recovers, the
  # count/reset machinery already supports it
  @max_soft_bounces 1

  def handle_bounce(%{id: id, email: email, reason: reason} = params) do
    case TargetEmail.one(message_id: id, email: email) do
      # ignore a bounce when not found
      nil ->
        warn("Could not find target email #{email} for message id #{id}")
        {:ok, %TargetEmail{}}

      target_email ->
        if params[:soft] do
          handle_soft_bounce(target_email, params)
        else
          Repo.update!(change(target_email, email_status: reason, error: params[:error]))
        end
    end
  end

  # a soft bounce is usually transient (greylisting, mailbox full), so only
  # disable the address after @max_soft_bounces consecutive ones; the count
  # is reset on successful delivery (TargetEmail.mark_one/mark_all :active)
  defp handle_soft_bounce(target_email, params) do
    count = target_email.soft_bounce_count + 1

    warn(
      "Soft bounce ##{count} for target email #{target_email.email}: #{params[:error] || "no reason given"}"
    )

    status = if count >= @max_soft_bounces, do: :bounce, else: target_email.email_status

    Repo.update!(
      change(target_email,
        email_status: status,
        soft_bounce_count: count,
        error: params[:error]
      )
    )
  end
end
