defmodule Proca.MessageTest do
  use Proca.DataCase
  import Proca.StoryFactory, only: [blue_story: 0]
  import Proca.Factory

  setup do
    story = blue_story()
    [page] = story[:pages]

    {:ok, source} = Proca.Source.get_or_create_by(params_for(:source))

    action =
      insert(:action, %{
        action_page: page,
        fields: %{
          "event" => "Warsaw",
          "friends" => 3
        },
        source: source
      })

    Map.put(story, :action, action)
  end

  describe "action_data in two versions" do
    setup %{action: action, org: org} do
      %{
        msg1: Proca.Stage.MessageV1.action_data(action, :deliver, org.id),
        msg2: Proca.Stage.MessageV2.action_data(action, :deliver, org.id)
      }
    end

    test "have common keys", %{
      action: a,
      pages: [page],
      msg1: m1,
      msg2: m2
    } do
      assert "event" in Map.keys(a.fields)

      assert m1["actionId"] == a.id
      assert m1["actionPageId"] == page.id
      assert m1["campaignId"] == page.campaign.id
      assert m1["orgId"] == page.org_id
      assert m1["action"]["actionType"] == "register"
      assert m1["campaign"]["name"] == a.campaign.name
      assert m1["stage"] == "deliver"
      assert m1["contact"]["email"] == a.supporter.email
      assert m1["contact"]["firstName"] == a.supporter.first_name
      assert m1["tracking"]["campaign"] == a.source.campaign
      assert m1["tracking"]["source"] == a.source.source
      assert m1["tracking"]["medium"] == a.source.medium
      assert m1["tracking"]["location"] == a.source.location

      assert m2["actionId"] == a.id
      assert m2["actionPageId"] == page.id
      assert m2["campaignId"] == page.campaign.id
      assert m2["orgId"] == page.org_id
      assert m2["action"]["actionType"] == "register"
      assert m2["campaign"]["name"] == a.campaign.name
      assert m2["stage"] == "deliver"
      assert m2["contact"]["email"] == a.supporter.email
      assert m2["contact"]["firstName"] == a.supporter.first_name
      assert m2["tracking"]["campaign"] == a.source.campaign
      assert m2["tracking"]["source"] == a.source.source
      assert m2["tracking"]["medium"] == a.source.medium
      assert m2["tracking"]["location"] == a.source.location
    end

    test "have different keys", %{
      action: a,
      pages: [page],
      msg1: m1,
      msg2: m2
    } do
      [%Proca.Contact{payload: contact_json}] = a.supporter.contacts
      {:ok, pii} = Jason.decode(contact_json)

      assert m1["privacy"]["communication"] == true
      assert m1["action"]["fields"]["event"] == "Warsaw"
      assert m1["action"]["fields"]["friends"] == 3
      assert m1["schema"] == "proca:action:1"
      assert m1["contact"]["ref"] == Proca.Supporter.base_encode(a.supporter.fingerprint)
      assert m1["contact"]["payload"] == contact_json

      assert m2["privacy"]["optIn"] == true
      assert m2["action"]["customFields"]["event"] == "Warsaw"
      assert m2["action"]["customFields"]["friends"] == 3
      assert m2["schema"] == "proca:action:2"
      assert m2["contact"]["contactRef"] == Proca.Supporter.base_encode(a.supporter.fingerprint)
      assert m2["contact"]["personalInfo"] == nil
      assert m2["contact"]["postcode"] == pii["postcode"]
      assert m2["contact"]["country"] == pii["country"]
      assert m2["contact"]["phone"] == pii["phone"]
      assert m2["contact"]["last_name"] == pii["last_name"]
      assert m2["contact"]["first_name"] == pii["first_name"]
    end
  end

  describe "targetExternalIds in V2" do
    setup %{action: action, org: org, pages: [page]} do
      targets = insert_list(2, :target, campaign: page.campaign)
      Enum.each(targets, &insert(:message, action: action, target: &1))

      update_org(org, custom_action_deliver: true, custom_action_deliver_target: true)

      %{external_ids: Enum.map(targets, & &1.external_id)}
    end

    test "has external ids of all targets when the setting is on", ctx do
      assert message(ctx.action, :deliver, ctx.org)["targetExternalIds"] == ctx.external_ids
    end

    test "still has them after the emails were sent (requeue)", ctx do
      Repo.update_all(Proca.Action.Message, set: [sent: true, dupe_rank: 0])

      assert message(ctx.action, :deliver, ctx.org)["targetExternalIds"] == ctx.external_ids
    end

    test "has no key when the setting is off", ctx do
      update_org(ctx.org, custom_action_deliver_target: false)

      refute Map.has_key?(message(ctx.action, :deliver, ctx.org), "targetExternalIds")
    end

    test "has no key without custom_action_deliver", ctx do
      update_org(ctx.org, custom_action_deliver: false)

      refute Map.has_key?(message(ctx.action, :deliver, ctx.org), "targetExternalIds")
    end

    test "has no key in confirm stages", ctx do
      for stage <- [:supporter_confirm, :action_confirm] do
        refute Map.has_key?(message(ctx.action, stage, ctx.org), "targetExternalIds")
      end
    end

    test "has no key when the action has no targets", ctx do
      action = insert(:action, action_page: ctx.action.action_page)

      refute Map.has_key?(message(action, :deliver, ctx.org), "targetExternalIds")
    end

    test "is only in the copy of the action page owner", ctx do
      other_org = insert(:org, custom_action_deliver: true, custom_action_deliver_target: true)

      insert(:contact, supporter: ctx.action.supporter, org: other_org)

      refute Map.has_key?(message(ctx.action, :deliver, other_org), "targetExternalIds")
      assert message(ctx.action, :deliver, ctx.org)["targetExternalIds"] == ctx.external_ids
    end

    test "is not added to V1", ctx do
      update_org(ctx.org, action_schema_version: 1)

      message = message(ctx.action, :deliver, ctx.org)
      assert message["schema"] == "proca:action:1"
      refute Map.has_key?(message, "targetExternalIds")
    end
  end

  defp update_org(org, settings) do
    Repo.get!(Proca.Org, org.id) |> Ecto.Changeset.change(settings) |> Repo.update!()
  end

  # load the action again, the same way as processing does, to see the current settings
  defp message(action, stage, org) do
    Repo.get!(Proca.Action, action.id)
    |> Proca.Stage.Processing.preload()
    |> Proca.Stage.Support.action_data(stage, org.id)
  end
end
