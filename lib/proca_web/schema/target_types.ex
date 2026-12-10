defmodule ProcaWeb.Schema.TargetTypes do
  @moduledoc """
  Schema decleration for Target and TargetEmail types
  """

  use Absinthe.Schema.Notation
  alias ProcaWeb.Resolvers
  import ProcaWeb.Resolvers.AuthNotation

  input_object :target_email_input do
    @desc "Email of target"
    field :email, non_null(:string)
    @desc "The status of email (normal or bouncing etc)"
    field :email_status, :email_status
  end

  object :target_email do
    @desc "Email of target"
    field :email, non_null(:string)
    @desc "The status of email (normal or bouncing etc)"
    field :email_status, non_null(:email_status)
    @desc "An error received when bouncing email was reported"
    field :error, :string
  end

  input_object :target_input do
    @desc "Name of target"
    field :name, :string
    @desc "external_id of target, unique within the campaign, used to upsert target"
    field :external_id, non_null(:string)
    @desc "Locale of this target (in which language do they read emails?)"
    field :locale, :string
    @desc "Area of the target"
    field :area, :string
    @desc "Custom fields, stringified json"
    field :fields, :json

    @desc """
    Full email list of this target. Existing emails not listed here are set to
    INACTIVE (not deleted). A BOUNCE, BLOCKED, SPAM or UNSUB status is kept even
    if the email is listed. Omit the field to leave the emails untouched.
    """
    field :emails, list_of(non_null(:target_email_input))
  end

  input_object :target_update_input do
    @desc "Name of target"
    field :name, :string
    @desc "Locale of this target (in which language do they read emails?)"
    field :locale, :string
    @desc "Area of the target"
    field :area, :string
    @desc "Custom fields, stringified json"
    field :fields, :json

    @desc """
    Email list of this target. Emails are matched by address: the ones listed
    are added or updated (including their status), the ones not listed are left
    untouched. To retire an email set its emailStatus to INACTIVE.
    """
    field :emails, list_of(non_null(:target_email_input))
  end

  interface :target do
    field :id, non_null(:string)
    @desc "Name of target"
    field :name, non_null(:string)
    @desc "external_id of target, unique within the campaign, used to upsert target"
    field :external_id, non_null(:string)
    @desc "Locale of this target (in which language do they read emails?)"
    field :locale, :string
    @desc "Area of the target"
    field :area, :string, default_value: ""
    @desc "Custom fields, stringified json"
    field :fields, :json, default_value: %{}

    resolve_type(fn
      # staffer of the org leading the target's campaign sees the emails
      %{campaign: %Proca.Campaign{org_id: org_id}},
      %{context: %{auth: %Proca.Auth{staffer: %{org_id: org_id}}}} ->
        :private_target

      _, %{context: %{auth: auth}} ->
        if Proca.Permission.can?(auth, [:instance_owner]),
          do: :private_target,
          else: :public_target

      # XXX add check for membership of campaign group - when we add them
      # %{campaign_id: cid}, %{context: %{auth: %Auth{group: %{campaign_id: cid}}}} -> :private_target

      _, _ ->
        :public_target
    end)
  end

  object :public_target do
    interface(:target)
    import_fields(:target)
  end

  object :private_target do
    interface(:target)
    import_fields(:target)

    @desc "Email list of this target"
    field :emails, non_null(list_of(:target_email))
  end

  object :target_queries do
    @desc "Get one MTT target of a campaign, by id, or by external_id and campaign_id"
    field :target, :target do
      @desc "Get by target id"
      arg(:id, :string)
      @desc "Get by target external_id (requires campaign_id)"
      arg(:external_id, :string)
      @desc "Campaign of the target, required with external_id"
      arg(:campaign_id, :integer)

      load(:target,
        by: [:id, :external_id],
        scope: [campaign_id: [:external_id]],
        preload: [:emails, :campaign]
      )

      determine_auth(for: :target)
      allow([:change_campaign_settings])

      resolve(&Resolvers.Target.return_from_context/3)
    end
  end

  object :target_mutations do
    @desc """
    Upsert multiple targets at once.
    external_id is used to decide if new target record is added, or existing one is updated.
    """
    field :upsert_targets, type: non_null(list_of(:private_target)) do
      @desc "List of targets"
      arg(:targets, non_null(list_of(non_null(:target_input))))
      @desc "Id of campaign these targets are added to"
      arg(:campaign_id, non_null(:integer))
      @desc "Action to perform on targets missing in targets list"
      arg(:outdated_targets, :outdated_targets)

      load(:campaign, by: [id: :campaign_id])
      determine_auth(for: :campaign)
      allow([:change_campaign_settings])

      resolve(&Resolvers.Target.upsert_targets/3)
    end

    @desc """
    Update one target of a campaign. Address it by id, or by external_id and
    campaign_id.
    Emails are merged by address, not replaced: listed emails are added or
    updated (including their status), unlisted ones are left untouched.
    """
    field :update_target, type: non_null(:private_target) do
      @desc "Target id"
      arg(:id, :string)
      @desc "Target external_id (requires campaign_id)"
      arg(:external_id, :string)
      @desc "Campaign of the target, required with external_id"
      arg(:campaign_id, :integer)
      @desc "Target attributes to change"
      arg(:input, non_null(:target_update_input))

      load(:target,
        by: [:id, :external_id],
        scope: [campaign_id: [:external_id]],
        preload: [:emails, :campaign]
      )

      determine_auth(for: :target)
      allow([:change_campaign_settings])

      resolve(&Resolvers.Target.update_target/3)
    end
  end
end
